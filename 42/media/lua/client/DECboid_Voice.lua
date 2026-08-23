-- /voice -- pick which DECtalk voice a speaker is synthesized with, and how
-- fast and how high they talk.
--
-- By default a speaker's voice is derived from their name (voiceForSpeaker in
-- DECboid_ChatHook.lua hashes the username onto one of the nine DECtalk
-- voices) and everyone talks at the config defaults. This window overrides
-- that per speaker.
--
-- Two different things happen when you set a voice, depending on whose it is:
--
--   Your own      is also PUBLISHED, so other players hear you that way too.
--                 Every client synthesizes every message itself, so the only
--                 thing that can travel is the choice. It rides in the local
--                 player's mod data, which the engine replicates: an
--                 ObjectModData packet identifying the player by online ID,
--                 relayed by the server to every client they're relevant to.
--                 That's an engine packet carrying plain table data, which is
--                 what keeps DECboid a client-side mod -- the server passes it
--                 along without needing a copy of DECboid itself.
--
--   Someone else's stays LOCAL. It re-casts how YOU hear them, and it
--                 outranks whatever they published, because your ears are the
--                 ones telling two Pauls apart.
--
-- Overrides live in the local player's mod data either way, so they survive a
-- restart and follow the save rather than being global to the install.

require "ISUI/ISCollapsableWindow"
require "ISUI/ISComboBox"
require "ISUI/ISButton"
require "ISUI/ISLabel"
require "ISUI/ISTextEntryBox"
require "Chat/ISChat"

-- Sample line for the Test button. Deliberately full of the sounds DECtalk
-- voices differ most on -- a short "hello" makes Betty and Rita nearly
-- indistinguishable.
local PREVIEW_TEXT = "This is how I sound. Testing, one, two, three."

local AUTOMATIC = "Automatic (from name)"

-- ---------------------------------------------------------------------------
-- Overrides: live table + persistence
-- ---------------------------------------------------------------------------
-- The live table is DECboid.voiceOverrides, owned by the chat hook (it's what
-- settingsForSpeaker reads on every message). This file is just the editor and
-- the thing that remembers it across sessions.

local MODDATA_KEY = "DECboidVoiceOverrides"

local function clamp(n, lo, hi)
    if n < lo then return lo end
    if n > hi then return hi end
    return n
end

local function localUsername()
    local player = getPlayer()
    if not player then return nil end
    local ok, name = pcall(function() return player:getUsername() end)
    if ok and name then return name end
    return nil
end

local function isKnownVoice(name)
    for i = 1, #DECboid.VOICES do
        if DECboid.VOICES[i] == name then return true end
    end
    return false
end

local function playerModData()
    local player = getPlayer()
    if not player then return nil end
    local md = player:getModData()
    md[MODDATA_KEY] = md[MODDATA_KEY] or {}
    return md[MODDATA_KEY]
end

-- Written back whole rather than incrementally: the table is a handful of
-- entries and copying it is cheaper than reasoning about which keys got
-- cleared.
local function saveOverrides()
    local store = playerModData()
    if not store then return end
    for key in pairs(store) do store[key] = nil end
    for speaker, o in pairs(DECboid.voiceOverrides) do
        store[speaker] = { voice = o.voice, speed = o.speed, pitch = o.pitch }
    end
end

-- Everything read back out of mod data is re-validated. It's a save file --
-- it can be older than the current voice list, hand-edited, or left over from
-- a config whose speed range has since changed.
local function loadOverrides()
    local store = playerModData()
    if not store then return end
    for speaker, o in pairs(store) do
        local entry = DECboid.sanitizeVoiceEntry(o)
        if entry then DECboid.voiceOverrides[speaker] = entry end
    end
end

-- Loading also re-publishes: mod data isn't re-sent on its own, so without
-- this a returning player would sound like their saved voice to themselves
-- and like the hash to everyone else until they next changed something. The
-- chat hook re-publishes periodically as you speak too, for clients that only
-- came into range later.
local function publishSelf()
    DECboid.publishVoice(DECboid.voiceOverrides[localUsername() or ""])
end

Events.OnGameStart.Add(function()
    loadOverrides()
    publishSelf()
end)

-- An override that matches the defaults in every field is not stored at all --
-- it would just be a slower way of spelling "automatic", and it would pin the
-- speaker to whatever the voice list hashes to today.
local function setOverride(speaker, voice, speed, pitch)
    local entry = {}
    if voice and isKnownVoice(voice) then entry.voice = voice end
    if speed and speed ~= DECboid.DEFAULT_SPEED then entry.speed = clamp(speed, DECboid.SPEED_MIN, DECboid.SPEED_MAX) end
    if pitch and pitch ~= DECboid.DEFAULT_PITCH then entry.pitch = clamp(pitch, DECboid.PITCH_MIN, DECboid.PITCH_MAX) end

    if entry.voice or entry.speed or entry.pitch then
        DECboid.voiceOverrides[speaker] = entry
    else
        DECboid.voiceOverrides[speaker] = nil
    end
    saveOverrides()

    -- Only your own choice goes out. An override you set on someone else is
    -- how you hear them, which is nobody else's business and would fight with
    -- their own setting if it were.
    if speaker == (localUsername() or "") then
        DECboid.publishVoice(DECboid.voiceOverrides[speaker])
    end
end

-- Console for the log, halo text for the player actually standing there --
-- /voice is typed by a human mid-game, and a reply that only lands in
-- console.txt may as well not exist. setHaloNote is guarded because it isn't
-- worth a Lua error if a build renames it.
local function notify(text)
    print("[DECboid] " .. text)
    local player = getPlayer()
    if player then
        pcall(function() player:setHaloNote(text, 200, 220, 255, 300) end)
    end
end

-- ---------------------------------------------------------------------------
-- Voice window
-- ---------------------------------------------------------------------------

DECboidVoiceWindow = ISCollapsableWindow:derive("DECboidVoiceWindow")

local PAD = 10
local ROW_H = 25
local LABEL_W = 110

function DECboidVoiceWindow:addRow(y, text)
    local label = ISLabel:new(PAD, y, ROW_H, text, 1, 1, 1, 1, UIFont.Small, true)
    label:initialise()
    self:addChild(label)
    return PAD + LABEL_W, self.width - PAD * 2 - LABEL_W
end

function DECboidVoiceWindow:createChildren()
    ISCollapsableWindow.createChildren(self)

    local y = self:titleBarHeight() + PAD
    local innerW = self.width - PAD * 2

    -- Speakers are whoever this client has actually heard talk (the chat hook
    -- collects them), with the local player pinned first so the common case is
    -- the default selection. There's no roster to read instead: someone you
    -- have never heard has no override worth setting, since you don't know
    -- what they currently sound like.
    local x, w = self:addRow(y, "Speaker")
    self.speakerCombo = ISComboBox:new(x, y, w, ROW_H)
    self.speakerCombo:initialise()
    self:addChild(self.speakerCombo)

    local me = localUsername()
    self.speakers = {}
    if me and me ~= "" then
        self.speakers[1] = me
        self.speakerCombo:addOption(me .. "  (you)")
    end
    for i = 1, #DECboid.knownSpeakers do
        local name = DECboid.knownSpeakers[i]
        if name ~= me then
            self.speakers[#self.speakers + 1] = name
            self.speakerCombo:addOption(name)
        end
    end
    if #self.speakers == 0 then
        -- Singleplayer usernames come back empty. The chat hook keys
        -- everything off that same empty string, so an entry under it is a
        -- valid override -- it just needs a label a human can read.
        self.speakers[1] = me or ""
        self.speakerCombo:addOption("You")
    end
    self.speakerCombo.selected = 1
    y = y + ROW_H + PAD / 2

    x, w = self:addRow(y, "Voice")
    self.voiceCombo = ISComboBox:new(x, y, w, ROW_H)
    self.voiceCombo:initialise()
    self:addChild(self.voiceCombo)
    self.voiceCombo:addOption(AUTOMATIC)
    for i = 1, #DECboid.VOICES do
        self.voiceCombo:addOption(DECboid.VOICES[i])
    end
    y = y + ROW_H + PAD / 2

    x, w = self:addRow(y, "Speed (wpm)")
    self.speedEntry = ISTextEntryBox:new("", x, y, w, ROW_H)
    self.speedEntry:initialise()
    self.speedEntry:instantiate()
    self.speedEntry:setOnlyNumbers(true)
    self:addChild(self.speedEntry)
    y = y + ROW_H + PAD / 2

    x, w = self:addRow(y, "Pitch")
    self.pitchEntry = ISTextEntryBox:new("", x, y, w, ROW_H)
    self.pitchEntry:initialise()
    self.pitchEntry:instantiate()
    self.pitchEntry:setOnlyNumbers(true)
    self:addChild(self.pitchEntry)
    y = y + ROW_H + PAD

    local btnW = (innerW - PAD * 2) / 3
    self.testBtn = ISButton:new(PAD, y, btnW, ROW_H, "Test", self, DECboidVoiceWindow.onTest)
    self.testBtn:initialise()
    self:addChild(self.testBtn)

    self.applyBtn = ISButton:new(PAD + btnW + PAD, y, btnW, ROW_H, "Apply", self, DECboidVoiceWindow.onApply)
    self.applyBtn:initialise()
    self:addChild(self.applyBtn)

    self.resetBtn = ISButton:new(PAD + (btnW + PAD) * 2, y, btnW, ROW_H, "Reset", self, DECboidVoiceWindow.onReset)
    self.resetBtn:initialise()
    self:addChild(self.resetBtn)
    y = y + ROW_H + PAD

    self.status = ISLabel:new(PAD, y, ROW_H, "", 0.75, 0.75, 0.75, 1, UIFont.Small, true)
    self.status:initialise()
    self:addChild(self.status)
    y = y + ROW_H

    -- Text is set by loadFields: whether a change travels depends on whose
    -- voice is selected.
    self.note = ISLabel:new(PAD, y, ROW_H, "", 0.6, 0.6, 0.6, 1, UIFont.Small, true)
    self.note:initialise()
    self:addChild(self.note)

    self.lastSpeakerIndex = nil
    self:loadFields()
    self:setHeight(y + ROW_H + PAD)
end

function DECboidVoiceWindow:selectedSpeaker()
    return self.speakers[self.speakerCombo.selected]
end

-- Fills the fields from whatever the selected speaker resolves to right now --
-- their override if they have one, otherwise the hashed voice and the
-- defaults. Showing the resolved values rather than blanks means Test always
-- auditions what you're looking at, and "Apply" on an untouched window is a
-- no-op rather than a surprise.
function DECboidVoiceWindow:loadFields()
    local speaker = self:selectedSpeaker()
    local override = DECboid.voiceOverrides[speaker]
    local voice, speed, pitch = DECboid.settingsForSpeaker(speaker)

    if override and override.voice then
        for i = 1, #DECboid.VOICES do
            if DECboid.VOICES[i] == override.voice then
                self.voiceCombo.selected = i + 1 -- +1 for the Automatic row
                break
            end
        end
    else
        self.voiceCombo.selected = 1
    end

    self.speedEntry:setText(tostring(speed))
    self.pitchEntry:setText(tostring(pitch))
    self.lastSpeakerIndex = self.speakerCombo.selected

    local mine = speaker == (localUsername() or "")
    if override then
        self.status:setName("Set by you -- " .. voice .. ".")
    elseif DECboid.broadcastEntryFor(speaker) then
        -- Worth distinguishing: "they picked this" and "the hash picked this"
        -- look identical in the fields, but only one of them is a choice you'd
        -- be overruling by hitting Apply.
        self.status:setName("Set by them -- " .. voice .. ".")
    else
        self.status:setName("Automatic -- hashed to " .. voice .. ".")
    end

    if mine then
        self.note:setName("Published -- other players hear this too.")
    else
        self.note:setName("Local -- changes only how you hear them.")
    end
end

-- ISComboBox's onChange callback is skipped on purpose: watching the selected
-- index here needs no assumptions about how the vanilla widget dispatches, and
-- prerender already runs every frame this window is open.
function DECboidVoiceWindow:prerender()
    ISCollapsableWindow.prerender(self)
    if self.speakerCombo.selected ~= self.lastSpeakerIndex then
        self:loadFields()
    end
end

-- A field the player has emptied, or filled with something out of range, is
-- read as "leave this alone" rather than as zero.
function DECboidVoiceWindow:fieldValues()
    local voice = nil
    if self.voiceCombo.selected > 1 then
        voice = DECboid.VOICES[self.voiceCombo.selected - 1]
    end
    local speed = clamp(tonumber(self.speedEntry:getText()) or DECboid.DEFAULT_SPEED,
        DECboid.SPEED_MIN, DECboid.SPEED_MAX)
    local pitch = clamp(tonumber(self.pitchEntry:getText()) or DECboid.DEFAULT_PITCH,
        DECboid.PITCH_MIN, DECboid.PITCH_MAX)
    return voice, math.floor(speed), math.floor(pitch)
end

function DECboidVoiceWindow:onTest()
    local voice, speed, pitch = self:fieldValues()
    local speaker = self:selectedSpeaker()
    -- Nothing is saved yet, so the preview has to be told the settings
    -- explicitly; and it always plays at the local player, since auditioning a
    -- voice at someone standing three blocks away is inaudible by design.
    if not DECboid.previewVoice(PREVIEW_TEXT, voice or DECboid.voiceForSpeaker(speaker), speed, pitch) then
        self.status:setName("Can't test right now.")
    end
end

function DECboidVoiceWindow:onApply()
    local voice, speed, pitch = self:fieldValues()
    local speaker = self:selectedSpeaker()
    setOverride(speaker, voice, speed, pitch)
    self.speedEntry:setText(tostring(speed))
    self.pitchEntry:setText(tostring(pitch))
    self.lastSpeakerIndex = self.speakerCombo.selected
    local resolved = DECboid.settingsForSpeaker(speaker)
    if DECboid.voiceOverrides[speaker] then
        self.status:setName("Saved -- " .. resolved .. " at " .. speed .. " wpm, pitch " .. pitch .. ".")
    else
        self.status:setName("Back to automatic -- hashed to " .. resolved .. ".")
    end
end

function DECboidVoiceWindow:onReset()
    -- Through setOverride rather than clearing the table directly, so that
    -- clearing your own entry also publishes the retraction. Dropping it
    -- silently would leave everyone else still hearing the old voice.
    setOverride(self:selectedSpeaker(), nil, nil, nil)
    self:loadFields()
end

function DECboidVoiceWindow:close()
    ISCollapsableWindow.close(self)
    self:removeFromUIManager()
    DECboidVoiceWindow.instance = nil
end

function DECboidVoiceWindow:new(x, y, width, height)
    local o = ISCollapsableWindow:new(x, y, width, height)
    setmetatable(o, self)
    self.__index = self
    o:setResizable(false)
    o:setTitle("DECboid Voice")
    return o
end

-- Rebuilt from scratch each time rather than re-shown: the speaker list grows
-- as people talk, and a stale dropdown is worse than a fresh one.
local function openVoiceWindow()
    if DECboidVoiceWindow.instance then
        DECboidVoiceWindow.instance:removeFromUIManager()
        DECboidVoiceWindow.instance = nil
    end
    local w, h = 380, 250
    local x = (getCore():getScreenWidth() - w) / 2
    local y = (getCore():getScreenHeight() - h) / 2
    local window = DECboidVoiceWindow:new(x, y, w, h)
    window:initialise()
    window:addToUIManager()
    DECboidVoiceWindow.instance = window
end

-- ---------------------------------------------------------------------------
-- /voice chat command
-- ---------------------------------------------------------------------------
-- Same wrapper approach as /sing (see DECboid_Sing.lua): purely client-side,
-- so it must be intercepted before ISChat ships the unrecognised command off
-- to the server. The two wrappers chain -- this file loads after
-- DECboid_Sing.lua alphabetically and captures its wrapper as its own "next",
-- so /sing still works.

local function setLocalVoice(voice)
    local me = localUsername() or ""
    local existing = DECboid.voiceOverrides[me]
    setOverride(me, voice, existing and existing.speed, existing and existing.pitch)
    notify("your voice is now " .. voice .. " (on this client)")
end

local function handleVoiceCommand(rest)
    local arg, value = rest:match("^(%S*)%s*(.-)%s*$")
    arg = (arg or ""):lower()

    if arg == "" then
        openVoiceWindow()
        return
    end

    if arg == "list" then
        notify("voices: " .. table.concat(DECboid.VOICES, ", "))
        return
    end

    if arg == "reset" then
        local me = localUsername() or ""
        setOverride(me, nil, nil, nil)
        notify("your voice is back to automatic (" .. DECboid.voiceForSpeaker(me) .. ")")
        return
    end

    if arg == "speed" or arg == "pitch" then
        local n = tonumber(value)
        if not n then
            notify("/voice " .. arg .. " needs a number")
            return
        end
        local me = localUsername() or ""
        local existing = DECboid.voiceOverrides[me] or {}
        local lo = arg == "speed" and DECboid.SPEED_MIN or DECboid.PITCH_MIN
        local hi = arg == "speed" and DECboid.SPEED_MAX or DECboid.PITCH_MAX
        n = clamp(math.floor(n), lo, hi)
        setOverride(me, existing.voice,
            arg == "speed" and n or existing.speed,
            arg == "pitch" and n or existing.pitch)
        notify("your " .. arg .. " is now " .. n)
        return
    end

    if isKnownVoice(arg) then
        setLocalVoice(arg)
        return
    end

    notify("no voice called \"" .. arg .. "\" -- try /voice list, or /voice on its own")
end

local nextOnCommandEntered = ISChat.onCommandEntered

function ISChat:onCommandEntered()
    local entry = ISChat.instance and ISChat.instance.textEntry
    local text = entry and entry:getText() or ""
    local command, rest = text:match("^%s*(%S+)%s*(.-)%s*$")

    if command and command:lower() == "/voice" then
        entry:setText("")
        ISChat.instance:unfocus()
        handleVoiceCommand(rest)
        return
    end

    return nextOnCommandEntered(self)
end

if ISChat.instance and ISChat.instance.textEntry then
    ISChat.instance.textEntry.onCommandEntered = ISChat.onCommandEntered
end
