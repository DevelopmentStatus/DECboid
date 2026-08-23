/* PZDECtalkBridge: watches <Zomboid>\DECboid_TTS\requests for *.json request
 * files, synthesizes each with DECtalk, and writes a WAV + response JSON to
 * <Zomboid>\DECboid_TTS\audio and \responses.
 *
 * IPC folder MUST live under the Zomboid user folder: PZ's sandboxed Lua
 * getFileWriter/getFileReader (zombie.Lua.LuaManager$GlobalObject) can only
 * write relative to ZomboidFileSystem.getCacheDir(), so this is the only
 * location the mod side can actually reach.
 */

#include <windows.h>
#include <mmsystem.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include "ttsapi.h"

#pragma comment(lib, "winmm.lib")
#pragma comment(lib, "advapi32.lib")

/* Lua side uses getModFileWriter("DECboid", ...) / getModFileReader(...),
 * which resolve relative to this mod's own "common" folder
 * (zombie.gameStates.ChooseGameInfo.Mod.getCommonDir(), confirmed by
 * decompiling) rather than the shared per-user Lua cache dir -- keeps all
 * IPC data inside the mod folder instead of leaking into the Zomboid user
 * root. (Plain getFileWriter/getFileReader are sandboxed to
 * <user.home>\Zomboid\Lua instead; do not use those for this mod's IPC.) */
#define MOD_ROOT_SUFFIX "\\Zomboid\\mods\\DECboid"
#define BASE_DIR_SUFFIX "\\common\\DECboid_TTS"
#define VOICE_SLOT_DIR_SUFFIX "\\42\\media\\sound\\DECboid"
#define POLL_MS 200

/* Project Zomboid's Steam app id -- workshop content for it lives under
 * <library>\steamapps\workshop\content\108600\<item id>\. */
#define PZ_APP_ID "108600"

static char g_modRoot[MAX_PATH];
static char g_baseDir[MAX_PATH];
static char g_requestsDir[MAX_PATH];
static char g_responsesDir[MAX_PATH];
static char g_audioDir[MAX_PATH];

/* Fixed per-voice content-registered sound slots (see DECboid_sounds.txt).
 * Overwritten in place after each synthesis so Lua can play a known,
 * properly-registered GameSound by name instead of constructing one at
 * runtime -- GameSound/GameSoundClip exposed no setters from Lua (see
 * project-pz-positional-audio memory). Order must match VOICES in
 * DECboid_ChatHook.lua / normalizeVoiceName below. */
static char g_voiceSlotDir[MAX_PATH];

VOID TTSCallbackRoutine(LONG lParam1, LONG lParam2, DWORD dwInstanceParam, UINT uiMsg)
{
    (VOID)lParam1; (VOID)lParam2; (VOID)dwInstanceParam; (VOID)uiMsg;
}

static int fileExists(const char *path)
{
    DWORD attr = GetFileAttributesA(path);
    return attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY);
}

static int dirExists(const char *path)
{
    DWORD attr = GetFileAttributesA(path);
    return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY);
}

/* HKCU\Software\Valve\Steam\SteamPath -- written by the Steam client itself,
 * forward slashes, not redirected between 32/64-bit processes since it's
 * under HKCU rather than HKLM\...\Wow6432Node. */
static int getSteamInstallPath(char *out, size_t outSz)
{
    HKEY hKey;
    if (RegOpenKeyExA(HKEY_CURRENT_USER, "Software\\Valve\\Steam", 0, KEY_READ, &hKey) != ERROR_SUCCESS) {
        return 0;
    }
    DWORD size = (DWORD)outSz;
    DWORD type;
    LONG r = RegQueryValueExA(hKey, "SteamPath", NULL, &type, (LPBYTE)out, &size);
    RegCloseKey(hKey);
    if (r != ERROR_SUCCESS || type != REG_SZ) return 0;
    for (char *p = out; *p; p++) if (*p == '/') *p = '\\';
    return 1;
}

/* Steam can span multiple drives ("library folders"). steamapps\libraryfolders.vdf
 * under the main install lists the rest as `"path"  "D:\\SteamLibrary"` entries
 * (backslashes doubled, Valve's own escaping) -- a full VDF parser is overkill
 * for one key, so this just scans for the literal "path" token. */
static void collectLibraryPaths(const char *steamPath, char libs[][MAX_PATH], int *count, int maxLibs)
{
    if (*count < maxLibs) {
        snprintf(libs[*count], MAX_PATH, "%s", steamPath);
        (*count)++;
    }

    char vdfPath[MAX_PATH];
    snprintf(vdfPath, sizeof(vdfPath), "%s\\steamapps\\libraryfolders.vdf", steamPath);
    FILE *f = fopen(vdfPath, "rb");
    if (!f) return;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > (1 << 20)) { fclose(f); return; }
    char *buf = (char *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return; }
    fread(buf, 1, (size_t)sz, f);
    buf[sz] = '\0';
    fclose(f);

    const char *p = buf;
    while (*count < maxLibs && (p = strstr(p, "\"path\"")) != NULL) {
        p += 6;
        const char *q = strchr(p, '"');
        if (!q) break;
        q++;
        const char *end = strchr(q, '"');
        if (!end) break;

        size_t len = (size_t)(end - q);
        if (len >= MAX_PATH) len = MAX_PATH - 1;
        char *dst = libs[*count];
        size_t o = 0;
        for (size_t i = 0; i < len && o + 1 < MAX_PATH; i++) {
            if (q[i] == '\\' && i + 1 < len && q[i + 1] == '\\') { dst[o++] = '\\'; i++; }
            else dst[o++] = q[i];
        }
        dst[o] = '\0';
        (*count)++;
        p = end + 1;
    }
    free(buf);
}

/* Searches every Steam library's workshop content for a subscribed item
 * whose payload is this mod, i.e. <item id>\mods\DECboid\42\mod.info exists.
 * Returns 1 and fills modRoot with .../mods/DECboid on the first match. */
static int findWorkshopModRoot(const char *steamPath, char *modRoot, size_t modRootSz)
{
    char libs[16][MAX_PATH];
    int libCount = 0;
    collectLibraryPaths(steamPath, libs, &libCount, 16);

    for (int i = 0; i < libCount; i++) {
        char contentDir[MAX_PATH];
        snprintf(contentDir, sizeof(contentDir), "%s\\steamapps\\workshop\\content\\%s", libs[i], PZ_APP_ID);
        if (!dirExists(contentDir)) continue;

        char pattern[MAX_PATH];
        snprintf(pattern, sizeof(pattern), "%s\\*", contentDir);
        WIN32_FIND_DATAA fd;
        HANDLE h = FindFirstFileA(pattern, &fd);
        if (h == INVALID_HANDLE_VALUE) continue;

        do {
            if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) &&
                strcmp(fd.cFileName, ".") != 0 && strcmp(fd.cFileName, "..") != 0) {
                char candidate[MAX_PATH];
                snprintf(candidate, sizeof(candidate), "%s\\%s\\mods\\DECboid", contentDir, fd.cFileName);
                char modInfo[MAX_PATH];
                snprintf(modInfo, sizeof(modInfo), "%s\\42\\mod.info", candidate);
                if (fileExists(modInfo)) {
                    snprintf(modRoot, modRootSz, "%s", candidate);
                    FindClose(h);
                    return 1;
                }
            }
        } while (FindNextFileA(h, &fd));
        FindClose(h);
    }
    return 0;
}

/* Prefers a local clone at %USERPROFILE%\Zomboid\mods\DECboid (the dev/manual
 * install path) and falls back to hunting it down in Steam Workshop content
 * when that's absent -- Workshop installs live under
 * steamapps\workshop\content\108600\<item id>\mods\DECboid, on whatever
 * drive/library the user put Steam on, not under the Zomboid user folder at
 * all. Falls back to the local path even when neither is found so directory
 * creation below still has somewhere to point, rather than crashing. */
static void buildPaths(const char *forcedModRoot)
{
    if (forcedModRoot && forcedModRoot[0]) {
        /* Passed explicitly by the launch wrapper, which lives right next to
         * the actual mod copy the game is loading -- always correct, and
         * skips the auto-detection below entirely. This matters when a
         * local dev clone AND a Steam Workshop subscription both exist on
         * the same machine: auto-detection prefers the local clone, but the
         * game may actually be running the Workshop copy, causing the
         * bridge to watch the wrong requests/ folder and silently time out
         * on every request (see project-pz-positional-audio memory /
         * DECboid_ChatHook.lua BRIDGE_TIMEOUT_MS comment). */
        snprintf(g_modRoot, MAX_PATH, "%s", forcedModRoot);
        printf("[bridge] using mod folder passed by launch wrapper: %s\n", g_modRoot);
        snprintf(g_baseDir, MAX_PATH, "%s%s", g_modRoot, BASE_DIR_SUFFIX);
        snprintf(g_requestsDir, MAX_PATH, "%s\\requests", g_baseDir);
        snprintf(g_responsesDir, MAX_PATH, "%s\\responses", g_baseDir);
        snprintf(g_audioDir, MAX_PATH, "%s\\audio", g_baseDir);
        snprintf(g_voiceSlotDir, MAX_PATH, "%s%s", g_modRoot, VOICE_SLOT_DIR_SUFFIX);
        return;
    }

    char userProfile[MAX_PATH];
    DWORD n = GetEnvironmentVariableA("USERPROFILE", userProfile, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) {
        fprintf(stderr, "Could not resolve %%USERPROFILE%%\n");
        exit(1);
    }

    char localRoot[MAX_PATH];
    snprintf(localRoot, MAX_PATH, "%s%s", userProfile, MOD_ROOT_SUFFIX);
    char localModInfo[MAX_PATH];
    snprintf(localModInfo, MAX_PATH, "%s\\42\\mod.info", localRoot);

    if (fileExists(localModInfo)) {
        snprintf(g_modRoot, MAX_PATH, "%s", localRoot);
        printf("[bridge] using local mod folder: %s\n", g_modRoot);
    } else {
        char steamPath[MAX_PATH];
        char found[MAX_PATH];
        if (getSteamInstallPath(steamPath, sizeof(steamPath)) &&
            findWorkshopModRoot(steamPath, found, sizeof(found))) {
            snprintf(g_modRoot, MAX_PATH, "%s", found);
            printf("[bridge] using Steam Workshop mod folder: %s\n", g_modRoot);
        } else {
            snprintf(g_modRoot, MAX_PATH, "%s", localRoot);
            fprintf(stderr,
                "[bridge] WARNING: DECboid not found locally or in Steam Workshop content -- "
                "falling back to %s (requests will queue with no one to answer them)\n",
                g_modRoot);
        }
    }

    snprintf(g_baseDir, MAX_PATH, "%s%s", g_modRoot, BASE_DIR_SUFFIX);
    snprintf(g_requestsDir, MAX_PATH, "%s\\requests", g_baseDir);
    snprintf(g_responsesDir, MAX_PATH, "%s\\responses", g_baseDir);
    snprintf(g_audioDir, MAX_PATH, "%s\\audio", g_baseDir);
    snprintf(g_voiceSlotDir, MAX_PATH, "%s%s", g_modRoot, VOICE_SLOT_DIR_SUFFIX);
}

static void ensureDir(const char *path)
{
    CreateDirectoryA(path, NULL); /* ignores ERROR_ALREADY_EXISTS */
}

/* CreateDirectoryA only creates the final path segment -- walks the path
 * creating each missing parent in order (42\media\sound\DECboid didn't
 * exist before the voice-slot sounds did). */
static void ensureDirRecursive(const char *path)
{
    char buf[MAX_PATH];
    size_t len = strlen(path);
    if (len >= sizeof(buf)) return;
    memcpy(buf, path, len + 1);

    for (size_t i = 0; i < len; i++) {
        if (buf[i] == '\\' && i > 2 /* skip the drive letter's colon-backslash */) {
            buf[i] = '\0';
            CreateDirectoryA(buf, NULL);
            buf[i] = '\\';
        }
    }
    CreateDirectoryA(buf, NULL);
}

/* ---- minimal JSON value extraction (fixed, known request schema only) ---- */

static const char *skipWs(const char *p)
{
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    return p;
}

/* Finds "key" in json text and returns pointer just after the following ':' */
static const char *findValue(const char *json, const char *key)
{
    char needle[128];
    snprintf(needle, sizeof(needle), "\"%s\"", key);
    const char *p = strstr(json, needle);
    if (!p) return NULL;
    p += strlen(needle);
    p = skipWs(p);
    if (*p != ':') return NULL;
    p++;
    return skipWs(p);
}

/* Extracts a JSON string value into out (size outSz). Handles \" \\ \n \t \\/ escapes. */
static int getJsonString(const char *json, const char *key, char *out, size_t outSz)
{
    const char *p = findValue(json, key);
    if (!p || *p != '"') { out[0] = '\0'; return 0; }
    p++;
    size_t o = 0;
    while (*p && *p != '"' && o + 1 < outSz) {
        if (*p == '\\' && *(p + 1)) {
            p++;
            switch (*p) {
                case 'n': out[o++] = '\n'; break;
                case 't': out[o++] = '\t'; break;
                case 'r': out[o++] = '\r'; break;
                case '"': out[o++] = '"'; break;
                case '\\': out[o++] = '\\'; break;
                case '/': out[o++] = '/'; break;
                default: out[o++] = *p; break;
            }
            p++;
        } else {
            out[o++] = *p++;
        }
    }
    out[o] = '\0';
    return 1;
}

static long getJsonInt(const char *json, const char *key, long def)
{
    const char *p = findValue(json, key);
    if (!p) return def;
    return strtol(p, NULL, 10);
}

/* ---- text sanitization ----
 *
 * Square-bracket markup is passed through to DECtalk on purpose: that's the
 * whole Moonbase Alpha experience -- inline voice commands ([:nb], [:dv ...],
 * [:rate 250]) and phoneme singing ([gey<800,13>ih<800,15>]) are typed
 * straight into chat and copy-pasted songs work verbatim.
 *
 * Commands are scoped to whoever typed them by construction: each chat
 * message is synthesized as its own DECtalk session (TextToSpeechStartupEx
 * per request), so markup in one player's line cannot leak into anybody
 * else's voice, and the per-speaker default voice picked in Lua is just a
 * prefix that the player's own commands override.
 *
 * A small denylist is still enforced, because in multiplayer this text
 * arrives from other players and a few DECtalk commands reach outside the
 * synthesizer: [:log] writes files, [:play] plays an arbitrary wav off the
 * local disk, [:pronounce] loads dictionary entries, [:dial]/[:debug]/
 * [:tsr]/[:power] poke hardware and engine internals. A denylist rather
 * than an allowlist so every legitimate DECtalk command -- including ones
 * only obscure copypastas use -- keeps working. */

static const char *const BLOCKED_COMMANDS[] = {
    "log", "play", "pronounce", "dial", "debug", "tsr", "power", NULL
};

static int isBlockedCommand(const char *name, size_t len)
{
    for (size_t i = 0; BLOCKED_COMMANDS[i]; i++) {
        if (strlen(BLOCKED_COMMANDS[i]) == len && _strnicmp(name, BLOCKED_COMMANDS[i], len) == 0) {
            return 1;
        }
    }
    return 0;
}

/* Copies text through, dropping control characters, and drops whole
 * [:command ...] groups whose command is denylisted. An unterminated '['
 * gets a ']' appended so a truncated/malformed line can't swallow the rest
 * of the utterance. */
static void sanitizeForSpeech(const char *in, char *out, size_t outSz)
{
    size_t o = 0;
    const char *p = in;

    while (*p && o + 1 < outSz) {
        unsigned char c = (unsigned char)*p;

        if (c == '[') {
            const char *close = strchr(p, ']');
            const char *end = close ? close + 1 : p + strlen(p);

            /* "[:" introduces a command; anything else is phoneme/singing
             * text, which is passed through untouched. */
            const char *q = skipWs(p + 1);
            if (*q == ':') {
                q = skipWs(q + 1);
                const char *nameStart = q;
                while (*q && (isalpha((unsigned char)*q) || *q == '_' || isdigit((unsigned char)*q))) q++;
                if (isBlockedCommand(nameStart, (size_t)(q - nameStart))) {
                    fprintf(stderr, "[bridge] dropped blocked command: %.*s\n",
                            (int)(end - p), p);
                    p = end;
                    continue;
                }
            }

            while (p < end && o + 1 < outSz) {
                unsigned char gc = (unsigned char)*p++;
                if (gc >= 0x20) out[o++] = (char)gc;
            }
            if (!close && o + 1 < outSz) out[o++] = ']';
            continue;
        }

        p++;
        if (c == '\r' || c == '\n') { out[o++] = ' '; continue; }
        if (c < 0x20) continue;
        out[o++] = (char)c;
    }
    out[o] = '\0';
}

/* Copies speaker into out, replacing anything outside [A-Za-z0-9_-] with '_'
 * so it's safe to paste into a filename -- speaker is player-controlled
 * (their own username, but usernames can contain characters Windows paths
 * can't). Empty/invalid input becomes "unknown" rather than an empty
 * component. */
static void sanitizeForFilename(const char *in, char *out, size_t outSz)
{
    size_t o = 0;
    for (const char *p = in; *p && o + 1 < outSz; p++) {
        unsigned char c = (unsigned char)*p;
        out[o++] = (isalnum(c) || c == '_' || c == '-') ? (char)c : '_';
    }
    out[o] = '\0';
    if (out[0] == '\0') snprintf(out, outSz, "unknown");
}

/* Each request leaves its synthesized wav in g_audioDir permanently -- it's
 * never read back by anything (Lua plays from the content-registered pool
 * slot, not this file), so without pruning it grows without bound for the
 * life of the mod folder. Keeps only the KEEP_PER_SPEAKER most recent files
 * for one speaker, deleting the rest. Filenames are "<speaker>__<id>.wav"
 * and id is a millisecond timestamp, so a plain lexicographic sort orders
 * them oldest to newest. */
#define KEEP_PER_SPEAKER 2

static int cmpFilename(const void *a, const void *b)
{
    return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static void pruneOldAudioForSpeaker(const char *safeSpeaker)
{
    char pattern[MAX_PATH];
    snprintf(pattern, sizeof(pattern), "%s\\%s__*.wav", g_audioDir, safeSpeaker);

    char *names[256];
    int count = 0;

    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA(pattern, &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) && count < 256) {
                names[count++] = _strdup(fd.cFileName);
            }
        } while (FindNextFileA(h, &fd));
        FindClose(h);
    }

    if (count > KEEP_PER_SPEAKER) {
        qsort(names, (size_t)count, sizeof(char *), cmpFilename);
        for (int i = 0; i < count - KEEP_PER_SPEAKER; i++) {
            char path[MAX_PATH];
            snprintf(path, sizeof(path), "%s\\%s", g_audioDir, names[i]);
            DeleteFileA(path);
        }
    }

    for (int i = 0; i < count; i++) free(names[i]);
}

static const char *normalizeVoiceName(const char *voice)
{
    static const char *known[] = { "paul", "betty", "harry", "frank", "dennis", "kit", "ursula", "rita", "wendy" };
    for (size_t i = 0; i < sizeof(known) / sizeof(known[0]); i++) {
        if (_stricmp(voice, known[i]) == 0) return known[i];
    }
    return "paul";
}

/* ---- DECtalk synthesis ---- */

static int synthesizeToWav(const char *text, const char *voice, long speed, long pitch, const char *outPath)
{
    LPTTS_HANDLE_T phTTS = NULL;
    MMRESULT mm;
    char markup[8192];
    char clean[3072];

    sanitizeForSpeech(text, clean, sizeof(clean));

    /* [:phoneme arpabet speak on] is set up-front, not left to the player, so
     * Moonbase Alpha songs work pasted in verbatim -- most of them open
     * straight into [gey<800,13>...] note groups without turning phoneme mode
     * on first, because MBA's own TTS had it on already. "on" only changes how
     * text INSIDE square brackets is read; ordinary prose outside brackets is
     * still spoken normally, so this costs plain chat nothing.
     *
     * The voice/rate/pitch defaults come first so anything the player types
     * ([:nb], [:rate 250], [:dv ...]) lands after them and wins. */
    snprintf(markup, sizeof(markup), "[:phoneme arpabet speak on][:name %s][:rate %ld][:pitch %ld]%s",
             normalizeVoiceName(voice), speed > 0 ? speed : 180, pitch > 0 ? pitch : 100, clean);

    mm = TextToSpeechStartupEx(&phTTS, WAVE_MAPPER, REPORT_OPEN_ERROR, TTSCallbackRoutine, 0);
    if (mm != MMSYSERR_NOERROR) {
        fprintf(stderr, "TextToSpeechStartupEx failed: %u\n", mm);
        return 0;
    }

    mm = TextToSpeechOpenWaveOutFile(phTTS, (char *)outPath, WAVE_FORMAT_1M16);
    if (mm != MMSYSERR_NOERROR) {
        fprintf(stderr, "TextToSpeechOpenWaveOutFile failed: %u\n", mm);
        TextToSpeechShutdown(phTTS);
        return 0;
    }

    mm = TextToSpeechSpeak(phTTS, markup, TTS_FORCE);
    if (mm != MMSYSERR_NOERROR) {
        fprintf(stderr, "TextToSpeechSpeak failed: %u\n", mm);
    }

    TextToSpeechSync(phTTS);
    TextToSpeechCloseWaveOutFile(phTTS);
    TextToSpeechShutdown(phTTS);

    return (mm == MMSYSERR_NOERROR);
}

static double wavDurationSeconds(const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) return 0.0;
    unsigned char header[44];
    if (fread(header, 1, 44, f) != 44) { fclose(f); return 0.0; }
    fclose(f);
    unsigned int sampleRate = header[24] | (header[25] << 8) | (header[26] << 16) | (header[27] << 24);
    unsigned short blockAlign = header[32] | (header[33] << 8);
    unsigned int dataSize = header[40] | (header[41] << 8) | (header[42] << 16) | (header[43] << 24);
    if (sampleRate == 0 || blockAlign == 0) return 0.0;
    return (double)dataSize / (double)blockAlign / (double)sampleRate;
}

/* ---- request processing ---- */

static void writeResponse(const char *id, int success, const char *wavPath, double duration, const char *errMsg)
{
    char respPath[MAX_PATH];
    snprintf(respPath, sizeof(respPath), "%s\\%s.json", g_responsesDir, id);
    FILE *f = fopen(respPath, "wb");
    if (!f) return;

    if (success) {
        fprintf(f, "{\"id\":\"%s\",\"success\":true,\"file\":\"%s\",\"duration\":%.3f}\n",
                id, wavPath, duration);
    } else {
        fprintf(f, "{\"id\":\"%s\",\"success\":false,\"error\":\"%s\"}\n", id, errMsg ? errMsg : "synthesis failed");
    }
    fclose(f);
}

static void processRequestFile(const char *filename)
{
    char reqPath[MAX_PATH];
    snprintf(reqPath, sizeof(reqPath), "%s\\%s", g_requestsDir, filename);

    FILE *f = fopen(reqPath, "rb");
    if (!f) return;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > 65536) { fclose(f); DeleteFileA(reqPath); return; }
    char *buf = (char *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return; }
    fread(buf, 1, (size_t)sz, f);
    buf[sz] = '\0';
    fclose(f);

    char id[64] = {0};
    char text[3072] = {0};
    char voice[64] = {0};
    char slot[64] = {0};
    char speaker[64] = {0};

    /* fall back to the filename (minus .json) as the id if the body omits one */
    {
        const char *dot = strrchr(filename, '.');
        size_t len = dot ? (size_t)(dot - filename) : strlen(filename);
        if (len >= sizeof(id)) len = sizeof(id) - 1;
        memcpy(id, filename, len);
        id[len] = '\0';
    }
    getJsonString(buf, "id", id, sizeof(id));
    getJsonString(buf, "text", text, sizeof(text));
    getJsonString(buf, "voice", voice, sizeof(voice));
    getJsonString(buf, "slot", slot, sizeof(slot));
    getJsonString(buf, "speaker", speaker, sizeof(speaker));
    long speed = getJsonInt(buf, "speed", 180);
    long pitch = getJsonInt(buf, "pitch", 100);
    free(buf);

    if (text[0] == '\0') {
        writeResponse(id, 0, NULL, 0.0, "empty or missing 'text' field");
        DeleteFileA(reqPath);
        return;
    }

    char safeSpeaker[64];
    sanitizeForFilename(speaker, safeSpeaker, sizeof(safeSpeaker));

    char wavPath[MAX_PATH];
    snprintf(wavPath, sizeof(wavPath), "%s\\%s__%s.wav", g_audioDir, safeSpeaker, id);

    printf("[bridge] synth id=%s voice=%s speed=%ld pitch=%ld text=%s\n",
           id, voice[0] ? voice : "(default)", speed, pitch, text);

    int ok = synthesizeToWav(text, voice, speed, pitch, wavPath);
    double duration = ok ? wavDurationSeconds(wavPath) : 0.0;

    /* Copy the freshly synthesized wav into the content-registered pool slot
     * Lua asked for (see DECboid_sounds.txt: DECboid_Utt_000..511), BEFORE
     * signalling success, so Lua never observes a "success" response before
     * the new audio is actually on disk where the sound engine will read it.
     *
     * Why a rotating POOL rather than one fixed file per voice: FMOD caches
     * every loaded sound by absolute file path permanently -- decompiling
     * FMODManager.loadSound shows fileToSoundMap is only ever get/put, never
     * cleared or invalidated. So overwriting one fixed file per voice makes
     * every later line replay the FIRST audio ever loaded from that path.
     * Lua rotates through the pool so each utterance lands on a path FMOD
     * has not cached yet. Slots are reused only after wrapping the pool.
     *
     * The slot name is validated as bare [A-Za-z0-9_] before being pasted
     * into a path, so a malformed/hostile request can't escape the sound
     * directory via .. or absolute paths. */
    if (ok) {
        int slotOk = (slot[0] != '\0');
        for (const char *p = slot; slotOk && *p; ++p) {
            if (!((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') ||
                  (*p >= '0' && *p <= '9') || *p == '_')) slotOk = 0;
        }

        char slotPath[MAX_PATH];
        if (slotOk) {
            snprintf(slotPath, sizeof(slotPath), "%s\\%s.wav", g_voiceSlotDir, slot);
        } else {
            /* Older requests (no "slot" field) still land on the per-voice
             * file so a stale Lua side keeps working, cache caveat and all. */
            snprintf(slotPath, sizeof(slotPath), "%s\\slot_%s.wav", g_voiceSlotDir, normalizeVoiceName(voice));
        }

        if (!CopyFileA(wavPath, slotPath, FALSE)) {
            fprintf(stderr, "[bridge] CopyFileA to sound slot failed (%lu): %s -> %s\n",
                    GetLastError(), wavPath, slotPath);
            ok = 0;
        }
    }

    writeResponse(id, ok, wavPath, duration, ok ? NULL : "DECtalk synthesis or slot copy failed");

    if (ok) pruneOldAudioForSpeaker(safeSpeaker);

    DeleteFileA(reqPath);
}

int main(int argc, char **argv)
{
    buildPaths(argc > 1 ? argv[1] : NULL);
    ensureDir(g_baseDir);
    ensureDir(g_requestsDir);
    ensureDir(g_responsesDir);
    ensureDir(g_audioDir);
    ensureDirRecursive(g_voiceSlotDir);

    printf("[bridge] watching %s\n", g_requestsDir);

    for (;;) {
        char pattern[MAX_PATH];
        snprintf(pattern, sizeof(pattern), "%s\\*.json", g_requestsDir);

        WIN32_FIND_DATAA fd;
        HANDLE h = FindFirstFileA(pattern, &fd);
        if (h != INVALID_HANDLE_VALUE) {
            do {
                if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) {
                    processRequestFile(fd.cFileName);
                }
            } while (FindNextFileA(h, &fd));
            FindClose(h);
        }

        Sleep(POLL_MS);
    }

    return 0;
}
