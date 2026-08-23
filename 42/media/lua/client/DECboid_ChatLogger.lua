-- Diagnostic-only: logs every chat message PZ hands to the chat panel.
-- Confirms Events.OnAddMessage fires for every channel/type before any TTS logic is added.

local function chatTypeName(message)
    local ok, chat = pcall(function() return message:getChat() end)
    if not ok or chat == nil then return "?" end
    local ok2, chatType = pcall(function() return chat:getType() end)
    if not ok2 or chatType == nil then return "?" end
    return tostring(chatType)
end

local function onDECboidAddMessage(message, tabID)
    local author = message:getAuthor()
    local text = message:getText()
    local ctype = chatTypeName(message)
    local isLocal = message:isLocal()
    local isOverhead = message:isOverHeadSpeech()

    print(string.format(
        "[DECboid] MESSAGE RECEIVED | tab=%s | type=%s | sender=%s | local=%s | overhead=%s | text=%s",
        tostring(tabID), ctype, tostring(author), tostring(isLocal), tostring(isOverhead), tostring(text)
    ))
end

Events.OnAddMessage.Add(onDECboidAddMessage)
