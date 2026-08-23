-- Single source of truth for the values that have to agree across the mod,
-- the generator, and the files on disk.
--
-- PZ loads media/lua/shared before media/lua/client, so DECboid_ChatHook.lua
-- can rely on this table already existing.
--
-- tools/Generate-Slots.ps1 PARSES this file to decide how many slot WAVs to
-- write and how many sounds to declare in DECboid_sounds.txt. Edit the values
-- here and re-run the generator; don't edit either of those by hand.

DECboid = DECboid or {}

-- Rotating pool of utterance slots. Must match the number of DECboid_Utt_NNN
-- entries in 42/media/scripts/DECboid_sounds.txt and the utt_NNN.wav files
-- backing them -- which is exactly why the generator reads it from here.
--
-- Wrapping past this reuses a slot and replays that slot's earlier audio,
-- because FMOD caches loaded sounds by path forever (see README). Size it
-- past what one session realistically says.
DECboid.POOL_SIZE = 512

-- DECtalk voices, in the order speakers are hashed onto them. The generator
-- writes one slot_<voice>.wav fallback file per entry.
--
-- Note: PZDECtalkBridge.exe has its own copy of this list in
-- normalizeVoiceName() (bridge.c) -- it's a native binary and can't read
-- this file, so changes here need a matching edit there.
DECboid.VOICES = { "paul", "betty", "harry", "frank", "dennis", "kit", "ursula", "rita", "wendy" }

-- Synthesis defaults, and the range /voice will clamp a typed value into.
-- The bridge passes speed/pitch straight to DECtalk, which quietly does its
-- own clamping -- these bounds exist so the UI can't hand it something wild
-- and then display a number the engine ignored.
DECboid.DEFAULT_SPEED = 180
DECboid.SPEED_MIN = 75
DECboid.SPEED_MAX = 600

DECboid.DEFAULT_PITCH = 100
DECboid.PITCH_MIN = 50
DECboid.PITCH_MAX = 250
