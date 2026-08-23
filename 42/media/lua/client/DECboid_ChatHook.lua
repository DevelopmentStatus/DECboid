-- Sends chat messages to the DECtalk bridge for TTS, then plays the result
-- positionally at the speaking player's location using PZ's own FMOD emitter
-- system -- inherits the engine's normal distance falloff and room/wall
-- muffling for free, since it goes through the same GameSound/emitter
-- pipeline as every other world sound (footsteps, zombie noises, etc).
--
-- IPC: writes JSON request files under <mod root>/common/DECboid_TTS/requests/,
-- which PZDECtalkBridge.exe polls, via getModFileWriter("DECboid", ...) --
-- resolves to this mod's own "common" folder (ChooseGameInfo.Mod.getCommonDir()),
-- confirmed by decompiling. Responses are polled back the same way.
--
-- Positional playback plays one of 9 FIXED, content-registered sounds
-- (DECboid_Voice_paul, _betty, ... -- see 42/media/scripts/DECboid_sounds.txt),
-- one per DECtalk voice, NOT a sound built at runtime. An earlier version
-- tried to construct a GameSound/GameSoundClip from Lua and crashed
-- ("attempted index of non-table") because neither class exposes any
-- setters -- they're populated once by the engine's content loader, not
-- meant to be built live. The bridge instead overwrites each voice's fixed
-- wav file on disk before reporting success, and Lua just plays that
-- voice's already-registered sound by name via emitter:playSoundImpl --
-- the same entry point every other world sound uses. See
-- project-pz-positional-audio memory for the full trail.
--
-- Speakers are deterministically hashed onto one of the 9 voices
-- (voiceForSpeaker), so two different players who land on the same voice
-- share that voice's slot -- each still plays through their OWN emitter
-- (character:getEmitter()), so simultaneous different speakers don't cut
-- each other off even when they share a voice. Only the same player's own
-- rapid, overlapping messages interrupt each other, which is expected.

-- Set true temporarily to trace, in console.txt, exactly which step drops a
-- message on a given client -- useful for diagnosing "I hear myself but not
-- other players" style multiplayer reports, since every client runs this same
-- pipeline independently for every chat message it receives.
local DEBUG_TRACE = true

local MOD_ID = "DECboid"
local REQUEST_DIR = "DECboid_TTS/requests/"
local RESPONSE_DIR = "DECboid_TTS/responses/"
local RESPONSE_POLL_INTERVAL_TICKS = 15

-- POOL_SIZE and VOICES live in media/lua/shared/DECboid_Config.lua, which PZ
-- loads before this file. They're shared because tools/Generate-Slots.ps1
-- reads the same values to decide what to write to disk -- keeping them here
-- would mean the mod and its own sound files could silently disagree.
local VOICES = DECboid.VOICES

-- Fires once per utterance, the moment its audio starts playing, with how
-- long that audio runs. DECboid_Sing.lua uses it to hold each song line until
-- the previous one has actually finished.
--
-- The duration has to come from the bridge (it measures the wav it just
-- synthesized and reports it in the response JSON) because nothing on the
-- Lua side knows it: FMOD offers no "sound finished" callback and no
-- queryable play position, and the length of a line is entirely a function of
-- the note durations inside its phoneme markup, so it can't be estimated from
-- the text either.
DECboid.utteranceListeners = {}

function DECboid.addUtteranceListener(fn)
    DECboid.utteranceListeners[#DECboid.utteranceListeners + 1] = fn
end

-- Failed synthesis notifies too, with a zero duration -- a listener waiting on
-- a line it will never hear should move on, not hang forever.
local function notifyUtterance(speaker, durationMs)
    for i = 1, #DECboid.utteranceListeners do
        local ok, err = pcall(DECboid.utteranceListeners[i], speaker, durationMs)
        if not ok then
            print("[DECboid] utterance listener error: " .. tostring(err))
        end
    end
end

local function voiceForSpeaker(name)
    name = tostring(name or "")
    local h = 0
    for i = 1, #name do
        h = (h * 31 + name:byte(i)) % 2147483647
    end
    return VOICES[(h % #VOICES) + 1]
end

DECboid.voiceForSpeaker = voiceForSpeaker

-- Per-speaker overrides, keyed by username, set from /voice
-- (DECboid_Voice.lua) and persisted in the local player's mod data. An entry
-- is { voice = <name or nil>, speed = <n or nil>, pitch = <n or nil> }; any
-- field left nil falls back to the hashed voice / the config defaults, so a
-- player who only wants a different speed keeps their automatic voice.
--
-- These are LOCAL. Synthesis happens on every client independently, so an
-- override only changes what THIS machine hears -- which is also why it's
-- keyed by speaker rather than being "my voice": the useful thing it buys you
-- is re-casting the people you listen to, not broadcasting a new voice.
DECboid.voiceOverrides = DECboid.voiceOverrides or {}

-- Everyone this client has heard talk, in first-heard order, so /voice can
-- offer them in a dropdown instead of making you type usernames.
DECboid.knownSpeakers = DECboid.knownSpeakers or {}

local function rememberSpeaker(name)
    for i = 1, #DECboid.knownSpeakers do
        if DECboid.knownSpeakers[i] == name then return end
    end
    DECboid.knownSpeakers[#DECboid.knownSpeakers + 1] = name
end

local function localUsername()
    local player = getPlayer()
    if not player then return nil end
    local ok, name = pcall(function() return player:getUsername() end)
    if ok and name then return name end
    return nil
end

-- Declared here, defined further down next to the playback code that's its
-- other caller: settingsForSpeaker needs it to reach a remote player's mod
-- data, and a local can only be closed over if it's already in scope.
local findPlayerByUsername

-- A speaker's own broadcast choice, published into their player mod data by
-- /voice and replicated to this client by the engine. See DECboid_Voice.lua
-- for how it gets here and why player mod data is the channel.
local BROADCAST_KEY = "DECboidVoice"

-- Last time we pushed our own entry out, shared by the explicit publish and
-- the throttled re-publish below.
local lastPublish = 0

-- Anything from mod data is re-validated before use: it's either a save file
-- that can predate the current voice list, or -- for the broadcast key -- a
-- table another machine wrote. Returns nil for an entry with nothing usable
-- left in it, so callers can treat "invalid" and "absent" the same way.
function DECboid.sanitizeVoiceEntry(o)
    if type(o) ~= "table" then return nil end
    local entry = {}
    for i = 1, #VOICES do
        if VOICES[i] == o.voice then entry.voice = o.voice end
    end
    local function num(v, lo, hi)
        if type(v) ~= "number" then return nil end
        v = math.floor(v)
        if v < lo then return lo end
        if v > hi then return hi end
        return v
    end
    entry.speed = num(o.speed, DECboid.SPEED_MIN, DECboid.SPEED_MAX)
    entry.pitch = num(o.pitch, DECboid.PITCH_MIN, DECboid.PITCH_MAX)
    if entry.voice or entry.speed or entry.pitch then return entry end
    return nil
end

-- Exported so /voice can tell "they picked this" apart from "nobody picked
-- anything and this is just the hash".
local broadcastEntry
function DECboid.broadcastEntryFor(name) return broadcastEntry(name) end

function broadcastEntry(name)
    local character = findPlayerByUsername(name)
    if not character then return nil end
    local ok, md = pcall(function() return character:getModData() end)
    if not ok or not md then return nil end
    return DECboid.sanitizeVoiceEntry(md[BROADCAST_KEY])
end

-- The three values that actually go into a request.
--
-- Precedence is: what you set for them, then what they set for themselves,
-- then the hash. Your own override outranks their broadcast on purpose --
-- it's your machine and your ears, and re-casting someone you can't tell
-- apart from another player shouldn't be undone the moment they pick a voice.
function DECboid.settingsForSpeaker(name)
    name = tostring(name or "")
    local mine = DECboid.voiceOverrides[name]
    local theirs = broadcastEntry(name)

    local function pick(field, fallback)
        if mine and mine[field] then return mine[field] end
        if theirs and theirs[field] then return theirs[field] end
        return fallback
    end

    return pick("voice", voiceForSpeaker(name)),
           pick("speed", DECboid.DEFAULT_SPEED),
           pick("pitch", DECboid.DEFAULT_PITCH)
end

-- Publishes the local player's own choice so other clients synthesize them
-- with it. `entry` is a sanitized table or nil to go back to automatic.
--
-- transmitModData on an IsoPlayer sends an ObjectModData packet that
-- identifies the player by online ID (MovingObject writes getOnlineID; the
-- receiving client resolves it through GameClient.IDToPlayerMap), and the
-- server relays it to every client the speaker is relevant to -- a far wider
-- radius than earshot, so anyone who could hear them has it. It's an engine
-- packet carrying plain table data, which is what lets this stay a
-- client-side mod: the server needs no copy of DECboid to pass it along.
function DECboid.publishVoice(entry)
    local me = getPlayer()
    if not me then return end
    local ok, md = pcall(function() return me:getModData() end)
    if not ok or not md then return end
    if entry then
        md[BROADCAST_KEY] = { voice = entry.voice, speed = entry.speed, pitch = entry.pitch }
    else
        md[BROADCAST_KEY] = nil
    end
    lastPublish = getTimestampMs()
    if isClient() then
        pcall(function() me:transmitModData() end)
    end
end

-- Nothing re-sends mod data on its own, so a client that only became relevant
-- to us later -- someone who joined, or walked in from across the map -- has
-- never seen our voice. Re-publishing as we speak covers that: the people who
-- can hear us are exactly the people the relay reaches, and speaking is the
-- moment it starts mattering. Throttled because it's per message.
local RETRANSMIT_INTERVAL_MS = 60000

local function republishSelf()
    local md = getPlayer() and getPlayer():getModData()
    if not md or not md[BROADCAST_KEY] then return end
    local now = getTimestampMs()
    if now - lastPublish < RETRANSMIT_INTERVAL_MS then return end
    lastPublish = now
    if isClient() then
        pcall(function() getPlayer():transmitModData() end)
    end
end

local nextId = 0
local function newRequestId()
    nextId = nextId + 1
    return tostring(getTimestampMs()) .. "_" .. tostring(nextId)
end

local function jsonEscape(s)
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\")
    s = s:gsub("\"", "\\\"")
    s = s:gsub("\n", "\\n")
    s = s:gsub("\r", "\\r")
    s = s:gsub("\t", "\\t")
    return s
end

-- Rotating pool of content-registered sound slots (DECboid_Utt_000..511,
-- see 42/media/scripts/DECboid_sounds.txt, backed by utt_000.wav..utt_511.wav).
--
-- This exists because FMOD caches every sound it loads by absolute file path
-- and NEVER invalidates it -- FMODManager.loadSound's fileToSoundMap is only
-- ever read from and written to, never cleared (confirmed by disassembly).
-- The previous design had one fixed wav per voice that the bridge overwrote
-- in place, which meant the engine kept replaying whatever was synthesized
-- into that path FIRST, for the whole session -- every later message
-- "repeated" the first one. Rotating means each new line lands on a path
-- FMOD hasn't loaded yet, so it actually gets read from disk.
--
-- Wrapping past POOL_SIZE reuses a slot and will replay that slot's earlier
-- audio, so the pool is sized well past what one session realistically says.
local POOL_SIZE = DECboid.POOL_SIZE
local poolIndex = -1

local function nextPoolSlot()
    poolIndex = (poolIndex + 1) % POOL_SIZE
    return string.format("utt_%03d", poolIndex)
end

local function soundNameForSlot(slot)
    -- "utt_037" -> "DECboid_Utt_037"
    return "DECboid_Utt_" .. slot:sub(5)
end

local function sendSpeechRequest(id, speaker, text, voice, speed, pitch, slot)
    local file = getModFileWriter(MOD_ID, REQUEST_DIR .. id .. ".json", true, false)
    if not file then
        print("[DECboid] ERROR: getModFileWriter failed for " .. id .. " (folder missing or extension not allowed)")
        return
    end

    local json = string.format(
        '{"id":"%s","speaker":"%s","text":"%s","voice":"%s","speed":%d,"pitch":%d,"slot":"%s"}',
        jsonEscape(id), jsonEscape(speaker), jsonEscape(text),
        jsonEscape(voice or "paul"), speed or 180, pitch or 100,
        jsonEscape(slot)
    )

    file:write(json)
    file:close()
end

-- pending[id] = speaker username, until the matching response shows up.
-- pendingCount is tracked separately rather than using next()/# on the table
-- to check emptiness -- Kahlua (PZ's Lua) doesn't expose next() as a global
-- (zero uses of it anywhere in the shipped client Lua), which is what
-- crashed checkResponses the first time this shipped.
local pending = {}
local pendingCount = 0

-- If PZDECtalkBridge.exe isn't running (player launched via Steam directly
-- instead of setting the Launch Options wrapper, see
-- PZTTS/DECboid-LaunchWrapper.bat), every request just sits in
-- requests/ forever -- nothing ever writes the matching response, so without
-- this, the only symptom is silence. A request that's waited this long is
-- treated as "bridge isn't there" and reported once, rather than left
-- pending forever (which would also leak pendingCount and stall /sing).
local BRIDGE_TIMEOUT_MS = 8000
local warnedNoBridge = false

local function warnBridgeMissing()
    if warnedNoBridge then return end
    warnedNoBridge = true
    local msg = "[DECboid] DECtalk bridge not responding -- TTS is off this session. " ..
        "Set your Steam Launch Options to run DECboid-LaunchWrapper.bat (see the Workshop page)."
    local ok = pcall(function()
        ISChat.instance:addLineInChat(msg, ISChat.instance.currentTabID)
    end)
    if not ok then
        print(msg)
    end
end

-- Returns the IsoPlayer object itself (not just a position snapshot), so
-- playback can use that character's OWN emitter -- the same mechanism a
-- radio's sound uses (bound to the object, follows it if it moves) rather
-- than a free-floating point emitter pinned to wherever they stood when the
-- message arrived.
function findPlayerByUsername(username)
    local me = getPlayer()
    if me and me:getUsername() == username then
        return me
    end
    local players = getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do
            local p = players:get(i)
            if p and p:getUsername() == username then
                return p
            end
        end
    end
    return nil
end

-- Plays this utterance's pool slot (DECboid_Utt_NNN) through the speaking
-- character's own emitter, so it inherits the engine's normal distance
-- falloff and room/wall muffling like any other world sound.
--
-- Earlier versions tried to build a GameSound/GameSoundClip from Lua at
-- runtime and mutate its fields directly -- that's what crashed with
-- "attempted index of non-table" (see project-pz-positional-audio memory).
-- Neither class exposes a single setter, Java-side or Lua-side; they're
-- populated once by the engine's own content loader, never at runtime.
-- Playing a *pre-registered* sound by name, which is exactly what every
-- other world sound does, sidesteps that entirely.
local function tryPlayPositional(character, slot)
    local soundName = soundNameForSlot(slot)
    local ok, err = pcall(function()
        character:getEmitter():playSoundImpl(soundName, character)
    end)
    if not ok then
        print("[DECboid] positional playback failed for " .. soundName .. ": " .. tostring(err))
    end
    return ok
end

local function readAll(reader)
    local out = {}
    local line = reader:readLine()
    while line do
        out[#out + 1] = line
        line = reader:readLine()
    end
    return table.concat(out)
end

local tickCounter = 0
local function checkResponses()
    if pendingCount == 0 then return end
    tickCounter = tickCounter + 1
    if tickCounter % RESPONSE_POLL_INTERVAL_TICKS ~= 0 then return end

    local now = getTimestampMs()
    for id, req in pairs(pending) do
        if now - req.sentAt > BRIDGE_TIMEOUT_MS then
            pending[id] = nil
            pendingCount = pendingCount - 1
            warnBridgeMissing()
            if not req.preview then
                notifyUtterance(req.speaker, 0)
            end
        else
            local ok, reader = pcall(getModFileReader, MOD_ID, RESPONSE_DIR .. id .. ".json", false)
            if ok and reader then
                local body = readAll(reader)
                reader:close()
                pending[id] = nil
                pendingCount = pendingCount - 1

                local success = body:match('"success"%s*:%s*true') ~= nil
                local durationMs = 0
                if success then
                    durationMs = (tonumber(body:match('"duration"%s*:%s*([%d%.]+)')) or 0) * 1000
                    local character = findPlayerByUsername(req.speaker)
                    if character then
                        if DEBUG_TRACE then
                            print("[DECboid][trace] response ok for " .. tostring(req.speaker) ..
                                ", playing slot " .. tostring(req.slot))
                        end
                        tryPlayPositional(character, req.slot)
                    else
                        print("[DECboid] could not find " .. tostring(req.speaker) .. " to attach speech to")
                    end
                else
                    print("[DECboid] synthesis failed for id=" .. id .. ": " .. tostring(body))
                end
                -- A /voice preview is not a chat line, and a song in progress
                -- must not treat it as the line it's waiting on.
                if not req.preview then
                    notifyUtterance(req.speaker, durationMs)
                end
            end
        end
    end
end
Events.OnTick.Add(checkResponses)

-- Synthesize one line as `speaker` and queue it for playback at that
-- character. Settings default to whatever /voice has that speaker set to;
-- passing them explicitly is how the /voice window auditions a change it
-- hasn't applied yet.
local function dispatch(speaker, text, voice, speed, pitch, preview)
    local dVoice, dSpeed, dPitch = DECboid.settingsForSpeaker(speaker)
    local id = newRequestId()
    local slot = nextPoolSlot()
    voice = voice or dVoice
    if DEBUG_TRACE then
        print(string.format("[DECboid][trace] dispatch id=%s speaker=%s voice=%s slot=%s",
            id, speaker, voice, slot))
    end
    sendSpeechRequest(id, speaker, text, voice, speed or dSpeed, pitch or dPitch, slot)
    pending[id] = { speaker = speaker, voice = voice, slot = slot, preview = preview, sentAt = getTimestampMs() }
    pendingCount = pendingCount + 1
end

-- Speak a sample line at the local player with settings that may not be saved
-- yet -- the Test button in /voice. Always the local player, never the speaker
-- being edited: auditioning a voice you can't hear (someone across the map, or
-- offline entirely) would tell you nothing.
function DECboid.previewVoice(text, voice, speed, pitch)
    local me = getPlayer()
    if not me then return false end
    dispatch(me:getUsername() or "", text, voice, speed, pitch, true)
    return true
end

-- Channels that should never be spoken aloud. "server" in particular is the
-- multiplayer MOTD -- a long multi-paragraph wall of text that fires the
-- moment you join, which is neither a person talking nor something anyone
-- wants read out. It also has no in-world speaker to attach to (author is
-- "Server", not a player), so it could never play positionally anyway.
local SKIP_CHAT_TYPES = {
    server = true,
    admin = true,
}

local function onDECboidAddMessage(message, tabID)
    if not message:isShowInChat() then
        if DEBUG_TRACE then print("[DECboid][trace] message not shown in chat, skipping") end
        return
    end

    local chatOk, chatType = pcall(function()
        return tostring(message:getChat():getType())
    end)
    if chatOk and chatType and SKIP_CHAT_TYPES[chatType] then
        if DEBUG_TRACE then print("[DECboid][trace] skipped chat type: " .. tostring(chatType)) end
        return
    end

    local author = message:getAuthor()
    local text = message:getText()
    if DEBUG_TRACE then
        print(string.format("[DECboid][trace] OnAddMessage author=%s chatType=%s text=%s",
            tostring(author), tostring(chatType), tostring(text)))
    end
    if text == nil or text == "" then return end
    if author == nil or author == "" or author == "Server" then return end

    rememberSpeaker(author)
    if author == localUsername() then republishSelf() end
    dispatch(author, text)
end

Events.OnAddMessage.Add(onDECboidAddMessage)
