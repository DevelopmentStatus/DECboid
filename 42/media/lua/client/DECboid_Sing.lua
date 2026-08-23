-- /sing -- pick a MoonTunes song from a dropdown and perform it line by line.
--
-- A song is just a list of chat lines (see DECboid_Songs.lua, generated from
-- tools/MoonTunes/songs.txt). Performing one means posting line 1 to say chat,
-- waiting for its audio to finish, posting line 2, and so on.
--
-- The lines go through processSayMessage rather than straight to the bridge on
-- purpose: they then travel the exact path a typed message does, so in
-- multiplayer the song reaches every other player's DECboid and everyone hears
-- it positionally, and locally it shows up in chat like anything else you say.
-- Nothing about singing is a special case downstream.
--
-- The one thing this needs that ordinary chat doesn't is knowing when a line
-- has finished. That can't be read back from FMOD (no completion callback, no
-- play position), and it can't be guessed from the text, since a line's length
-- is the sum of the note durations inside its phoneme markup. So it comes from
-- DECboid.addUtteranceListener, which the chat hook fires when a line's audio
-- starts, carrying the bridge-measured length of the wav it just synthesized.
--
-- Lines must not overlap: every message from one player plays through that
-- player's own emitter, and a second sound on the same emitter cuts the first
-- one off mid-note. Waiting is what makes a song a song rather than its last
-- line.

require "ISUI/ISCollapsableWindow"
require "ISUI/ISComboBox"
require "ISUI/ISButton"
require "ISUI/ISLabel"
require "Chat/ISChat"

-- Breath between lines. Long enough that consecutive lines don't run together
-- into one slur, short enough not to break the tempo of a fast song.
local GAP_MS = 250

-- How long to wait for a line's audio before giving up on it and singing the
-- next one anyway. Generous: it covers bridge startup, DECtalk synthesis, and
-- the response poll interval, and it only ever elapses when something is
-- actually broken (bridge not running, synthesis failed). Skipping forward
-- beats leaving a half-sung song wedged with no way to tell it's stuck.
local SYNTH_TIMEOUT_MS = 20000

-- ---------------------------------------------------------------------------
-- Performance state
-- ---------------------------------------------------------------------------
-- nil when not singing. Otherwise:
--   song     the DECboid.SONGS entry being performed
--   index    which of song.lines was posted last (0 before the first)
--   phase    "synth" = posted, waiting for audio to start
--            "clip"  = audio playing, waiting for it to run out
--   waitUntil  ms timestamp this phase gives up / moves on at
local performance = nil

local function localUsername()
    local player = getPlayer()
    if not player then return nil end
    local ok, name = pcall(function() return player:getUsername() end)
    if ok then return name end
    return nil
end

local function isSinging()
    return performance ~= nil
end

local function stopSinging()
    if not performance then return false end
    local song = performance.song
    performance = nil
    print("[DECboid] /sing stopped: " .. song.name)
    return true
end

local function singNextLine()
    if not performance then return end

    performance.index = performance.index + 1
    local lines = performance.song.lines
    if performance.index > #lines then
        print("[DECboid] /sing finished: " .. performance.song.name)
        performance = nil
        return
    end

    -- Phase is set before posting, not after: posting synchronously raises
    -- OnAddMessage, and the utterance listener has to already see "synth" by
    -- the time the response for this line comes back.
    performance.phase = "synth"
    performance.waitUntil = getTimestampMs() + SYNTH_TIMEOUT_MS

    local ok, err = pcall(processSayMessage, lines[performance.index])
    if not ok then
        print("[DECboid] /sing could not post line " .. performance.index .. ": " .. tostring(err))
        performance = nil
    end
end

local function startSong(song)
    if not song or not song.lines or #song.lines == 0 then return end
    -- Starting a new song while one is running replaces it rather than
    -- refusing: the currently playing clip finishes on its own, and the new
    -- song's first line lands after it.
    performance = { song = song, index = 0 }
    print("[DECboid] /sing started: " .. song.name .. " (" .. #song.lines .. " lines)")
    singNextLine()
end

-- The chat hook fires this when ANY player's utterance starts playing, so it
-- has to filter down to our own -- otherwise someone else talking nearby would
-- advance our song.
local function onUtterance(speaker, durationMs)
    if not performance or performance.phase ~= "synth" then return end

    -- An empty local username means singleplayer, where nobody else can be
    -- speaking, so any utterance at all is ours. Matching strictly there would
    -- strand every line on the timeout instead.
    local me = localUsername()
    if me and me ~= "" and speaker ~= me then return end

    performance.phase = "clip"
    performance.waitUntil = getTimestampMs() + (durationMs or 0) + GAP_MS
end

local function onSingTick()
    if not performance then return end
    if getTimestampMs() < performance.waitUntil then return end

    if performance.phase == "synth" then
        print("[DECboid] /sing: no audio for line " .. performance.index ..
              " of \"" .. performance.song.name .. "\" -- skipping ahead (is the bridge running?)")
    end
    singNextLine()
end

Events.OnTick.Add(onSingTick)

-- Registered on game start rather than at file load so it doesn't depend on
-- client Lua files loading in alphabetical order for DECboid.addUtteranceListener
-- to exist yet.
Events.OnGameStart.Add(function()
    if DECboid and DECboid.addUtteranceListener then
        DECboid.addUtteranceListener(onUtterance)
    else
        print("[DECboid] /sing disabled: DECboid_ChatHook.lua did not load")
    end
end)

-- ---------------------------------------------------------------------------
-- Song picker window
-- ---------------------------------------------------------------------------

DECboidSingWindow = ISCollapsableWindow:derive("DECboidSingWindow")

local PAD = 10
local ROW_H = 25

function DECboidSingWindow:createChildren()
    ISCollapsableWindow.createChildren(self)

    local th = self:titleBarHeight()
    local y = th + PAD
    local innerW = self.width - PAD * 2

    local label = ISLabel:new(PAD, y, ROW_H, "Song", 1, 1, 1, 1, UIFont.Small, true)
    label:initialise()
    self:addChild(label)
    y = y + ROW_H

    -- Deliberately NOT setEditable(true), tempting as a filter box is with
    -- 90-odd songs: vanilla's filtering only hides rows from the drawing pass,
    -- while ISScrollingListBox:rowAt still counts them, so clicking a filtered
    -- result selects a different song than the one under the cursor. Typing a
    -- name is served by "/sing <name>" instead.
    self.combo = ISComboBox:new(PAD, y, innerW, ROW_H)
    self.combo:initialise()
    self:addChild(self.combo)
    for i = 1, #DECboid.SONGS do
        self.combo:addOptionWithData(DECboid.SONGS[i].name, DECboid.SONGS[i])
    end
    if #DECboid.SONGS > 0 then self.combo.selected = 1 end
    y = y + ROW_H + PAD

    local btnW = (innerW - PAD) / 2
    self.singBtn = ISButton:new(PAD, y, btnW, ROW_H, "Sing", self, DECboidSingWindow.onSing)
    self.singBtn:initialise()
    self:addChild(self.singBtn)

    self.stopBtn = ISButton:new(PAD + btnW + PAD, y, btnW, ROW_H, "Stop", self, DECboidSingWindow.onStop)
    self.stopBtn:initialise()
    self:addChild(self.stopBtn)
    y = y + ROW_H + PAD

    self.status = ISLabel:new(PAD, y, ROW_H, "", 0.8, 0.8, 0.8, 1, UIFont.Small, true)
    self.status:initialise()
    self:addChild(self.status)

    self:setHeight(y + ROW_H + PAD)
end

function DECboidSingWindow:prerender()
    ISCollapsableWindow.prerender(self)
    self.stopBtn:setEnable(isSinging())
    if isSinging() then
        self.status:setName(string.format("Singing %s -- line %d / %d",
            performance.song.name, performance.index, #performance.song.lines))
    else
        self.status:setName("")
    end
end

function DECboidSingWindow:onSing()
    local song = self.combo:getSelectedData()
    if song then startSong(song) end
end

function DECboidSingWindow:onStop()
    stopSinging()
end

function DECboidSingWindow:close()
    ISCollapsableWindow.close(self)
    self:removeFromUIManager()
    DECboidSingWindow.instance = nil
end

function DECboidSingWindow:new(x, y, width, height)
    local o = ISCollapsableWindow:new(x, y, width, height)
    setmetatable(o, self)
    self.__index = self
    o:setResizable(false)
    o:setTitle("MoonTunes")
    return o
end

local function openPicker()
    if DECboidSingWindow.instance then
        DECboidSingWindow.instance:removeFromUIManager()
        DECboidSingWindow.instance = nil
    end
    local w, h = 340, 160
    local x = (getCore():getScreenWidth() - w) / 2
    local y = (getCore():getScreenHeight() - h) / 2
    local window = DECboidSingWindow:new(x, y, w, h)
    window:initialise()
    window:addToUIManager()
    DECboidSingWindow.instance = window
end

-- ---------------------------------------------------------------------------
-- /sing chat command
-- ---------------------------------------------------------------------------
-- Wrapping ISChat.onCommandEntered rather than registering a server command:
-- /sing is purely client-side (it drives this client's own UI and its own
-- chat), and an unrecognised slash command would otherwise be shipped to the
-- server by the "not a chat stream" branch and bounce back as an error.
--
-- The wrapper is installed at file load, which runs before ISChat's window is
-- ever built -- createChildren copies whatever ISChat.onCommandEntered points
-- at into the text entry, so it picks this up. The instance is patched too, in
-- case the chat window already exists (Lua reload during a session).

-- Exact name first, then the only song whose name contains the query. An
-- ambiguous query falls through to the picker rather than guessing, since
-- picking the wrong song is a thing you have to sit through.
local function findSong(query)
    query = query:lower()
    local matches = {}
    for i = 1, #DECboid.SONGS do
        local name = DECboid.SONGS[i].name:lower()
        if name == query then return DECboid.SONGS[i] end
        if name:find(query, 1, true) then
            matches[#matches + 1] = DECboid.SONGS[i]
        end
    end
    if #matches == 1 then return matches[1] end
    return nil, #matches
end

local function handleSingCommand(rest)
    if rest:lower() == "stop" then
        if not stopSinging() then
            print("[DECboid] /sing stop: nothing is being sung")
        end
        return
    end

    if rest ~= "" then
        local song, matchCount = findSong(rest)
        if song then
            startSong(song)
            return
        end
        print("[DECboid] /sing: " .. (matchCount == 0 and "no song matches " or
              matchCount .. " songs match ") .. "\"" .. rest .. "\" -- opening the list")
    end

    openPicker()
end

local originalOnCommandEntered = ISChat.onCommandEntered

function ISChat:onCommandEntered()
    local entry = ISChat.instance and ISChat.instance.textEntry
    local text = entry and entry:getText() or ""
    local command, rest = text:match("^%s*(%S+)%s*(.-)%s*$")

    if command and command:lower() == "/sing" then
        entry:setText("")
        ISChat.instance:unfocus()
        handleSingCommand(rest)
        return
    end

    return originalOnCommandEntered(self)
end

if ISChat.instance and ISChat.instance.textEntry then
    ISChat.instance.textEntry.onCommandEntered = ISChat.onCommandEntered
end
