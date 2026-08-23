# DECboid

Client-side DECtalk text-to-speech for Project Zomboid (Build 42) chat.

Every chat message a player sends is synthesized with the original DECtalk
engine and played back **positionally in the world**, from the speaking
character's own emitter -- so it inherits the game's normal distance falloff
and wall/room muffling, exactly like footsteps or a zombie groan. Speakers are
deterministically hashed onto one of nine DECtalk voices (Paul, Betty, Harry,
Frank, Dennis, Kit, Ursula, Rita, Wendy), so a given player always sounds like
the same person. `/voice` overrides that per speaker, and `/sing` performs a
song line by line -- both are covered in
[docs/COMMANDS.md](docs/COMMANDS.md), the in-game reference.

## How it works

PZ's Lua sandbox can't call a TTS engine, so synthesis lives in a small native
helper and the two halves talk over files.

```
Chat message (Lua)                    PZDECtalkBridge.exe (C)
      |                                        |
      | write common/DECboid_TTS/requests/<id>.json
      |--------------------------------------->|
      |                                        | DECtalk synth
      |                                        | overwrite 42/media/sound/DECboid/utt_NNN.wav
      |   read common/DECboid_TTS/responses/<id>.json
      |<---------------------------------------|
      |
      | character:getEmitter():playSoundImpl("DECboid_Utt_NNN", character)
      v
   world audio
```

Two things about that pipeline are non-obvious and were expensive to learn:

**Sounds must be pre-registered, not built at runtime.** An early version tried
to construct a `GameSound`/`GameSoundClip` from Lua and crashed with `attempted
index of non-table`. Neither class exposes a single setter -- they're populated
once by the engine's content loader. So the mod ships 512 content-registered
sound slots (`DECboid_Utt_000`..`_511`, declared in
[42/media/scripts/DECboid_sounds.txt](42/media/scripts/DECboid_sounds.txt)) and
the bridge just overwrites the backing `.wav` on disk before reporting success.

**The slots have to rotate.** FMOD caches every sound it loads by absolute file
path and never invalidates it (`FMODManager.loadSound`'s `fileToSoundMap` is
only ever read from and written to). With one fixed file per voice, the engine
replayed whatever was synthesized into that path *first*, for the entire
session. Rotating through 512 slots means each new line lands on a path FMOD
hasn't loaded yet.

IPC goes through `getModFileWriter("DECboid", ...)`, which resolves to this
mod's own `common/` folder rather than leaking into the Zomboid user root.

## Layout

| Path | What |
| --- | --- |
| `42/` | The mod itself. `mod.info` must live here, not at the repo root, for Build 42 to see it. |
| `42/media/lua/shared/DECboid_Config.lua` | Pool size and voice list -- read by the mod *and* the generator. |
| `42/media/lua/client/DECboid_ChatHook.lua` | Hooks `Events.OnAddMessage`, dispatches requests, plays results. |
| `42/media/lua/client/DECboid_ChatLogger.lua` | Diagnostic-only chat message dump. |
| `42/media/lua/client/DECboid_Sing.lua` | `/sing` -- song picker and the line-by-line sequencer. |
| `42/media/lua/client/DECboid_Voice.lua` | `/voice` -- per-speaker voice/speed/pitch overrides and their window. |
| `42/media/lua/shared/DECboid_Songs.lua` | The song table (generated from `songs.txt`). |
| `42/media/scripts/DECboid_sounds.txt` | The 512 registered utterance slots. |
| `42/media/sound/DECboid/` | Backing WAVs for those slots (generated, gitignored). |
| `tools/Generate-Slots.ps1` | Regenerates those WAVs and the sound script. |
| `tools/MoonTunes/songs.txt` | Editable song source -- the thing you add songs to. |
| `tools/MoonTunes/Generate-Songs.ps1` | Compiles `songs.txt` into `DECboid_Songs.lua`. |
| `PZTTS/bridge/` | `PZDECtalkBridge.exe` source and build script. |
| `PZTTS/tests/` | Standalone DECtalk smoke test. |
| `PZTTS/DECboid-LaunchWrapper.bat` | Steam Launch Options wrapper -- starts the bridge around Steam's own launch, no separate script to run. |
| `PZTTS/Launch-DECboid.ps1` | Standalone alternative: starts bridge, launches the game itself, stops bridge on exit. |
| `common/DECboid_TTS/` | Runtime IPC folders (gitignored contents). |
| `docs/COMMANDS.md` | Player-facing reference for `/voice` and `/sing`. |

## Setup

### 1. Get the bridge

Steam Workshop doesn't allow `.exe`/`.dll` uploads, so if you installed
DECboid through Workshop, `PZTTS/bridge/build/` is empty -- this step is not
optional for you. A local git clone has the same gap, since the built bridge
is gitignored.

**Easiest: download the prebuilt bridge.** Grab `DECboid-Bridge.zip` from the
[latest release](https://github.com/DevelopmentStatus/DECboid/releases/latest)
and extract it into `PZTTS/bridge/build/`, so `PZDECtalkBridge.exe`,
`DECtalk.dll`, and `dtalk_us.dic` all sit next to each other there.

**Alternative: build it yourself.** The DECtalk engine source is **not
vendored here** (~409 MB with its own git history). Clone it into
`PZTTS/dectalk/`:

```bash
git clone https://github.com/dectalk/dectalk PZTTS/dectalk
```

Build DECtalk with the VS2022 scripts it ships (`devops/vs2022/dt_buildall.bat`,
then `dt_copyfiles.bat`), then build the bridge:

```bash
PZTTS/bridge/build.bat
```

`build.bat` expects VS2022 Community at the default install path; edit the
`vcvars64.bat` line if yours differs.

**Gotcha:** `DECtalk.dll` and `dtalk_us.dic` must sit in the bridge's working
directory. `TextToSpeechStartup` fails without the dictionary next to the exe,
not merely on `PATH`.

### 2. Generate the sound slots

The slot WAVs are build output, not source -- the bridge overwrites them in
place as you play, so they're gitignored. A fresh clone has none, and the mod
will not load until you create them:

```bash
powershell -ExecutionPolicy Bypass -File tools\Generate-Slots.ps1
```

That writes 512 silent placeholders plus the nine per-voice fallback files, and
regenerates [DECboid_sounds.txt](42/media/scripts/DECboid_sounds.txt) to match.
Existing slots are left alone unless you pass `-Force`, so re-running it is
safe mid-session.

Pool size and the voice list live in
[DECboid_Config.lua](42/media/lua/shared/DECboid_Config.lua) -- the mod reads
them at runtime and the generator parses them out of the same file, so there's
one number to change rather than three. Either edit it and re-run the
generator, or let `-PoolSize` do both:

```bash
powershell -ExecutionPolicy Bypass -File tools\Generate-Slots.ps1 -PoolSize 1024
```

That writes the new value back to the config before generating, so the config
never describes a pool different from what's on disk. Shrinking the pool leaves
the now-undeclared WAVs behind; they're inert, and `-Force` doesn't remove them.

### 3. Install the mod

This repo is meant to live at `%USERPROFILE%\Zomboid\mods\DECboid` -- the bridge
hardcodes that path when resolving the IPC folders. Enable **DECboid** in the
in-game mod list.

### 4. Play

PZ's Lua sandbox can't start `PZDECtalkBridge.exe` itself (no `io`/process API
reaches it, and there's no supported way for a mod to get its own code into
the game's classpath), so something outside PZ has to start the bridge before
you speak. The bridge is a normal Windows exe and DECtalk is a synchronous
native call, so a crash in it can't take the game down with it -- that's also
why this stays a separate process instead of, say, a JNI wrapper baked
straight into the game's JVM.

**Recommended: Steam Launch Options wrapper (one-time setup).** Right-click
**Project Zomboid** in your Steam Library -> **Properties** -> **Launch
Options**, and paste:

```
"<path to this mod>\PZTTS\DECboid-LaunchWrapper.bat" %command%
```

Steam substitutes `%command%` with its own real launch invocation, so the
wrapper starts the bridge, lets Steam launch the game normally and wait for
it, then stops the bridge it started. Steam still owns the actual game
process -- overlay, achievements, and any of Steam's own launch options keep
working. Set this once; every future launch through Steam (including the
Workshop version once published) picks it up automatically.

**Alternative: standalone launcher**, if you'd rather not touch Steam's
settings:

```bash
PZTTS/Launch-DECboid.bat
```

That starts the bridge, launches Project Zomboid with `-debug` itself
(bypassing Steam), and stops the bridge when the game exits. Edit `$GameExe`
in [Launch-DECboid.ps1](PZTTS/Launch-DECboid.ps1) to point at your install.

If you skip both and launch through Steam directly, chat will silently do
nothing until DECboid notices no response has come back after 8 seconds --
then it prints a one-time warning in chat pointing back here, rather than
staying silent forever.

## Voices (`/voice`)

Type `/voice` to open a window that overrides who sounds like what: pick a
speaker, give them one of the nine voices (or leave it automatic), set their
rate and pitch, and audition it with **Test** before applying. `/voice wendy`,
`/voice speed 250`, and `/voice reset` do the same thing for your own voice
without the window. Overrides persist in the character's mod data.

Setting **your own** voice publishes it -- other players hear you that way
too. Setting **someone else's** is local to you, and outranks whatever they
chose: two regulars who both hashed onto Paul stop sounding like one person,
whatever they've picked for themselves. Resolution order is your override,
then their broadcast, then the hash.

The choice travels in the local player's mod data (`transmitModData` ->
`ObjectModData`, the player identified by online ID, relayed to every client
they're relevant to). That's a stock engine packet carrying plain table data,
so the mod stays client-side -- **the server doesn't need a copy of DECboid**
to pass it along. Mod data is never re-sent on its own, so DECboid
re-publishes on load and, throttled, as you speak.

Full field-by-field reference: [docs/COMMANDS.md](docs/COMMANDS.md).

## Singing (`/sing`)

Type `/sing` in chat to open a dropdown of the bundled MoonTunes songs, pick
one, and hit **Sing**. `/sing <name>` skips the dropdown when the text matches
exactly one song, and `/sing stop` cuts the performance short.

A song is a list of chat lines. They're posted **one at a time**, each waiting
for the previous one's audio to finish before the next goes out -- which is
what makes it a song rather than its last line. Two reasons it has to work that
way:

- Every message from one player plays through that player's own emitter, and a
  second sound on the same emitter cuts the first one off mid-note.
- Nothing on the Lua side can tell when a clip ends. FMOD exposes no completion
  callback and no play position, and a line's length is the sum of the note
  durations inside its phoneme markup, so it can't be estimated from the text
  either. The bridge measures the WAV it just synthesized and reports the length
  in its response; `DECboid.addUtteranceListener` hands that to the sequencer.

If a line's audio never arrives (bridge not running, synthesis failed), the
sequencer skips ahead after 20 s rather than wedging silently.

Lines go through `processSayMessage`, the same path a typed message takes, so
in multiplayer the song reaches every other player's DECboid and everyone hears
it positionally. Nothing about singing is a special case downstream.

### Adding songs

Add to [songs.txt](tools/MoonTunes/songs.txt) -- `# Song Name` opens a song,
following lines are its chat lines, `;` comments, blank lines ignored -- then:

```bash
powershell -ExecutionPolicy Bypass -File tools\MoonTunes\Generate-Songs.ps1
```

The game can't read `songs.txt` where it lives: `tools/` isn't shipped to the
Lua VM, and client Lua can't read arbitrary files outside the mod's `common`
folder. So it's compiled into
[DECboid_Songs.lua](42/media/lua/shared/DECboid_Songs.lua), which is committed
so a fresh clone runs without a build step. Never edit the generated file.

## Notes

- `server` and `admin` chat are skipped -- the MOTD is a wall of text with no
  in-world speaker to attach to.
- Slots wrap after `POOL_SIZE` utterances and replay that slot's earlier audio,
  since FMOD still has the old path cached. Raise it if you run sessions long
  enough to hear it.
- The bridge keeps its own copy of the voice list in `normalizeVoiceName()`
  ([bridge.c](PZTTS/bridge/src/bridge.c)) -- it's a compiled binary and can't
  read the Lua config, so adding a voice means editing both.
- Client-side only. Other players don't hear your TTS; everyone runs their own.

## Credits

DECtalk engine by Digital Equipment Corporation, via the
[dectalk/dectalk](https://github.com/dectalk/dectalk) restoration project.
