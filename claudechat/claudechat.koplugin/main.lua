--[[
Claude chat: each conversation is one HTML file in <home>/Claude, shown in a full-screen chat view (one question
and its reply at a time, follow-ups under the latest) and also readable as a book (fonts, margins, TOC of questions).
The file carries its own state (session id, turns) in a leading comment, so it survives moves and renames.
Replies come from the Mac relay (claudechat/relay.py), which runs `claude -p` on the subscription, and are shown
live as Claude writes them.
In the book, steering links at the end use the claude: scheme and are caught before ReaderLink treats them as
external. Selecting text adds Claude buttons to the highlight dialog: in a chat they continue it, in any other
book they start a new chat about the passage.
]]
local DataStorage = require("datastorage")
local Device = require("device")
local JSON = require("json")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffi = require("ffi")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local _ = require("gettext")
local T = ffiutil.template
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
-- While a plugin loads, package.path holds only its own folder, so the shared paper kit is added by hand.
local PLUGINS = DIR:match("^(.*/)[^/]+/$")
if not package.path:find("paperkit.koplugin", 1, true) then
    package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
end
local Keyboard = require("paper.keyboard")
local Toast = require("paper.toast")

local HEADER = "<!--claudechat "
local REQUEST_TIMEOUT_S = 600
local CONNECT_TIMEOUT_S = 15
-- Longest silence before giving up; Claude Code can take ~15 s to start on a cold Mac.
local READ_TIMEOUT_S = 60
-- How often the live page picks up new text: about one e-ink partial refresh.
local LIVE_REFRESH_S = 0.4
-- Wait after each failed attempt; the last entry is just the pause before giving up.
local RETRY_DELAYS_S = { 2, 4, 8, 16, 0 }
local MODELS = { { id = "haiku", text = "Haiku" }, { id = "sonnet", text = "Sonnet" }, { id = "opus", text = "Opus" } }
local EFFORTS = { { id = "low", text = "Low" }, { id = "medium", text = "Med" }, { id = "high", text = "High" },
                  { id = "max", text = "Max" } }
local DEFAULT_MODEL = "sonnet"
local DEFAULT_EFFORT = "medium"
local SERIF = "NotoSerif-Regular.ttf"
local SERIF_BOLD = "NotoSerif-Bold.ttf"

local STEER = {
    { id = "deeper", text = _("Go deeper"),
      prompt = "Go deeper into what you just said: the mechanisms, the nuances, the parts that are less obvious." },
    { id = "example", text = _("Example"),
      prompt = "Give one vivid, concrete example or short story that makes your last answer tangible." },
    { id = "simpler", text = _("Simpler"),
      prompt = "Explain your last answer again in simple terms for a curious newcomer, with an everyday analogy." },
    { id = "shorter", text = _("Shorter"),
      prompt = "Condense your last answer to its essence in one short paragraph." },
    { id = "counter", text = _("Counterpoint"),
      prompt = "Give the strongest counterpoint or opposing view to your last answer, argued fairly." },
}

local LOOKUP = {
    { id = "simple", text = _("Explain simply"), label = "In simple terms: %s",
      prompt = "Explain \"%s\" in simple terms, briefly, with an everyday analogy." },
    { id = "more", text = _("More on that"), label = "More on %s",
      prompt = "Tell me more about \"%s\": what matters about it and why." },
    { id = "etymology", text = _("Etymology"), label = "Etymology of %s",
      prompt = "Give the etymology of \"%s\": its roots, how its meaning shifted, and related words. Keep it short." },
    { id = "similar", text = _("Similar concepts"), label = "Concepts near %s",
      prompt = "Name and briefly explain concepts similar or closely related to \"%s\", and how each differs." },
}

local ClaudeChat = WidgetContainer:extend{
    name = "claudechat",
    is_doc_only = false,
}

local function config()
    return G_reader_settings:readSetting("claudechat") or {}
end

local function saveConfig(cfg)
    G_reader_settings:saveSetting("claudechat", cfg)
end

-- A reader paired with 127.0.0.1 runs its own relay; start.sh does nothing when it already runs.
local LOCAL_START = "/mnt/onboard/.adds/claudechat/start.sh"
local function startLocalRelay()
    local host = config().host
    if not host or host:sub(1, 10) ~= "127.0.0.1:" then return end
    os.execute("sh " .. LOCAL_START .. " >/dev/null 2>&1 &")
end

local function chatsDir()
    local home = G_reader_settings:readSetting("home_dir") or require("device").home_dir or DataStorage:getDataDir()
    local dir = home .. "/Claude"
    if lfs.attributes(dir, "mode") ~= "directory" then
        lfs.mkdir(dir)
    end
    return dir
end

local function escape(text)
    return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

-- Shared by the book and the chat view: what Claude may use besides prose.
local CONTENT_CSS = [[
table { border-collapse: collapse; margin: 0.8em 0; }
th, td { border: 1px solid black; padding: 0.2em 0.5em; text-align: left; vertical-align: top; }
img { max-width: 100%; }
img { display: block; margin: 0.8em auto; }
]]

local function shorten(text, max)
    text = util.cleanupSelectedText(text):gsub("%s+", " ")
    if #text <= max then return text end
    local cut = text:sub(1, max):gsub("[\192-\255][\128-\191]*$", "") -- never split a UTF-8 character
    return cut .. "…"
end

-- Reads the state comment at the top of a chat file; nil for any other file.
local function loadChat(file)
    if not file or not file:match("%.html$") then return end
    local f = io.open(file, "r")
    if not f then return end
    local first = f:read("*l")
    f:close()
    if not first or first:sub(1, #HEADER) ~= HEADER then return end
    local state = first:sub(#HEADER + 1):gsub("%-%->$", "")
    local ok, chat = pcall(JSON.decode, state)
    if ok and type(chat) == "table" then return chat end
end

local function render(chat)
    local out = {}
    -- "--" ends an HTML comment; in JSON it can only sit inside a string, where - decodes back to "-".
    local state = JSON.encode(chat):gsub("%-%-", "-\\u002d")
    table.insert(out, HEADER .. state .. "-->")
    table.insert(out, [[<html><head><meta charset="utf-8"/><title>]] .. escape(chat.title) .. [[</title><style>
h1 { font-size: 1.4em; text-align: center; margin: 1em 0 1.5em; }
h2 { font-size: 1em; font-style: italic; font-weight: normal; text-align: left; page-break-before: auto;
     margin: 2.2em 0 0.9em; padding-top: 0.6em; border-top: 1px solid #888; }
h3 { font-size: 1em; font-variant: small-caps; margin: 1.2em 0 0.4em; }
p { text-indent: 0; margin: 0 0 0.7em; text-align: justify; }
blockquote { margin: 0.6em 1.5em; font-style: italic; }
p.steer { text-align: center; margin-top: 2.5em; line-height: 2.2; text-indent: 0; page-break-inside: avoid; }
p.steer a { text-decoration: none; font-weight: bold; white-space: nowrap; hyphens: none; }
]] .. CONTENT_CSS .. [[</style></head><body>]])
    table.insert(out, "<h1>" .. escape(chat.title) .. "</h1>")
    for i, turn in ipairs(chat.turns) do
        if turn.role == "user" then
            table.insert(out, '<h2 id="t' .. i .. '">' .. escape(turn.label or turn.text) .. "</h2>")
        else
            table.insert(out, '<div id="t' .. i .. '">' .. turn.html .. "</div>")
        end
    end
    local links = {}
    for _, s in ipairs(STEER) do
        table.insert(links, '<a href="claude:' .. s.id .. '">' .. escape(s.text) .. "</a>")
    end
    table.insert(out, '<p class="steer">' .. table.concat(links, " · ") .. "<br/>"
        .. '<a href="claude:ask">' .. escape(_("Ask…")) .. '</a> · <a href="claude:new">'
        .. escape(_("New chat")) .. "</a></p></body></html>")
    return table.concat(out, "\n")
end

local function saveChat(file, chat)
    local f, err = io.open(file .. ".part", "w")
    if not f then return false, err end
    f:write(render(chat))
    f:close()
    return os.rename(file .. ".part", file)
end

-- One plain HTTP POST that hands body bytes to on_body the moment they arrive (luasocket's http.request
-- waits for 2 KB blocks). Returns the error, or nil once the relay closed the connection.
local function postStreaming(host, path, headers, body, on_body)
    local socket = require("socket")
    local address, port = host:match("^([^:]+):?(%d*)$")
    local sock = socket.tcp()
    sock:settimeout(CONNECT_TIMEOUT_S)
    local ok, err = sock:connect(address, tonumber(port) or 80)
    if not ok then return err end
    local request = { "POST " .. path .. " HTTP/1.0", "Host: " .. host, "Content-Length: " .. #body }
    for name, value in pairs(headers) do
        table.insert(request, name .. ": " .. value)
    end
    sock:send(table.concat(request, "\r\n") .. "\r\n\r\n" .. body)
    sock:settimeout(0.2)
    local head, in_body, idle_since = "", false, socket.gettime()
    while true do
        local data, recv_err, partial = sock:receive(8192)
        local chunk = data or partial or ""
        if chunk ~= "" then
            idle_since = socket.gettime()
            if in_body then
                on_body(chunk)
            else
                head = head .. chunk
                local split = head:find("\r\n\r\n", 1, true)
                if split then
                    in_body = true
                    if #head > split + 3 then on_body(head:sub(split + 4)) end
                end
            end
        end
        if recv_err == "closed" then break end
        if recv_err and recv_err ~= "timeout" then
            sock:close()
            return recv_err
        end
        if socket.gettime() - idle_since > READ_TIMEOUT_S then
            sock:close()
            return "timeout"
        end
    end
    sock:close()
end

-- Runs in a forked subprocess: streams the relay's reply (one JSON object per line) into fd as it arrives.
-- Only "no answer at all" is retried: Wi-Fi waking up or the relay restarting clear within seconds, while a
-- relay error reply means Claude itself failed and gets the Retry button instead.
local function streamFromRelay(cfg, payload, fd)
    local socket = require("socket")
    local body = JSON.encode(payload)
    local headers = { ["Content-Type"] = "application/json", ["X-Key"] = cfg.key }
    local err
    for _, delay in ipairs(RETRY_DELAYS_S) do
        local received = false
        err = postStreaming(cfg.host, "/chat/stream", headers, body, function(chunk)
            received = true
            ffiutil.writeToFD(fd, chunk)
        end)
        if received then return end
        socket.sleep(delay)
    end
    ffiutil.writeToFD(fd, JSON.encode({
        error = T("The Mac relay at %1 did not answer (%2). Is the Mac awake?", cfg.host, tostring(err)) }))
end

local function readAvailable(fd)
    local size = ffiutil.getNonBlockingReadSize(fd) or 0
    if size <= 0 then return "" end
    local buffer = ffi.new("char[?]", size)
    local got = tonumber(ffi.C.read(fd, buffer, size))
    return got > 0 and ffi.string(buffer, got) or ""
end

-- Reading settings, all changed in the settings pane; size and margin are in unscaled pixels.
local TEXT_DEFAULTS = { text_size = 24, line_spacing = 1.4, margin = 14 }
local TEXT_SIZE_MIN, TEXT_SIZE_MAX = 14, 40

local function textSetting(cfg, key)
    return cfg[key] or TEXT_DEFAULTS[key]
end

-- Footer items default to shown.
local function shown(cfg, key)
    return cfg[key] ~= false
end

-- Up or down along a side edge runs what the reader's Gestures plugin has there (frontlight and warmth by
-- default); full-screen windows otherwise swallow those swipes before the reader sees them. The dispatched events
-- go to the top widget only, so the window lends them to the reader's UI while they run.
local function edgeSlide(window, ges)
    if ges.ges ~= "swipe" or (ges.direction ~= "north" and ges.direction ~= "south") then return false end
    local ui = require("apps/reader/readerui").instance or require("apps/filemanager/filemanager").instance
    local gestures = ui and ui.gestures and ui.gestures.data and ui.gestures.data.gesture_reader
    if not gestures then return false end
    local w = Screen:getWidth()
    local left = G_defaults:readSetting("DSWIPE_ZONE_LEFT_EDGE")
    local right = G_defaults:readSetting("DSWIPE_ZONE_RIGHT_EDGE")
    local side = ges.pos.x < w * (left.x + left.w) and "left" or ges.pos.x >= w * right.x and "right"
    if not side then return false end
    local actions = gestures["one_finger_swipe_" .. side .. "_edge_" .. (ges.direction == "north" and "up" or "down")]
    if not actions then return false end
    window.active_widgets = { ui }
    require("dispatcher"):execute(actions, { gesture = ges })
    window.active_widgets = nil
    return true
end

-- The chat view (view.lua), a paper-kit Page built on these helpers.
local ChatView = dofile(DIR .. "view.lua"){
    config = config, save_config = saveConfig, text_setting = textSetting, shown = shown,
    text_size_min = TEXT_SIZE_MIN, text_size_max = TEXT_SIZE_MAX,
    escape = escape, shorten = shorten, edge_slide = edgeSlide, steer = STEER, content_css = CONTENT_CSS,
}

-- Today's chats show the time, older ones the day: "17:52", "9 Nov".
local function shortDate(t)
    if os.date("%Y%m%d", t) == os.date("%Y%m%d") then return os.date("%H:%M", t) end
    return tonumber(os.date("%d", t)) .. os.date(" %b", t)
end

-- Every chat file, newest first, titled from its state.
local function listChats()
    local dir = chatsDir()
    local chats = {}
    for name in lfs.dir(dir) do
        if name:match("%.html$") then
            local path = dir .. "/" .. name
            local state = loadChat(path)
            table.insert(chats, { path = path, title = state and state.title or (name:gsub("%.html$", "")),
                mtime = lfs.attributes(path, "modification") or 0 })
        end
    end
    table.sort(chats, function(a, b) return a.mtime > b.mtime end)
    return chats
end

local TEXT_STEPS = {
    { key = "text_size", label = _("Size"), step = 1, min = TEXT_SIZE_MIN, max = TEXT_SIZE_MAX, format = "%d" },
    { key = "line_spacing", label = _("Spacing"), step = 0.1, min = 1.0, max = 2.2, format = "%.1f" },
    { key = "margin", label = _("Margin"), step = 2, min = 0, max = 40, format = "%d px" },
}

local SHOW = {
    { key = "show_pages", label = _("Page numbers") },
    { key = "show_context", label = _("Context used") },
    { key = "show_five_hour", label = _("5h limit") },
}

-- Opening prompt editor: the paper keyboard, multi-line; an empty prompt clears it.
local function editOpening(cfg, change)
    Keyboard.ask{
        learn = true,
        title = _("Opening prompt"),
        icon = "claude",
        text = cfg.opening or "",
        hint = _("How Claude should answer"),
        enter = "check",
        multiline = true,
        allow_empty = true,
        onSubmit = function(typed)
            local text = util.trim(typed)
            change("opening", text ~= "" and text or nil)
        end,
    }
end

function ClaudeChat:init()
    startLocalRelay()
    self.ui.menu:registerToMainMenu(self)
    if not self.ui.document then return end
    self:addHighlightButtons()
    if loadChat(self.ui.document.file) then
        self:catchSteerLinks()
    end
end

function ClaudeChat:addToMainMenu(menu_items)
    menu_items.claudechat = {
        text = _("Claude"),
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("New chat…"), keep_menu_open = false, callback = function() self:askNewChat() end },
            { text = _("Chats"), callback = function() self:open() end },
            { text = _("Settings"), callback = function() self:showSettings() end },
        },
    }
end

function ClaudeChat:editRelay(on_saved)
    Keyboard.ask{
        title = _("Mac relay"),
        icon = "world",
        text = config().host or "",
        hint = "192.168.1.10:8787",
        enter = "check",
        layer = "symbols",
        allow_empty = true,
        onSubmit = function(typed)
            local cfg = config()
            cfg.host = util.trim(typed)
            saveConfig(cfg)
            on_saved()
        end,
    }
end

-- The Shelf's Claude tile. It stays under an open chat, so closing the chat comes back to the list.
function ClaudeChat:open()
    if self.chats_window then return end
    local window
    window = dofile(DIR .. "chats.lua"):new{
        list = listChats,
        short_date = shortDate,
        edge_slide = edgeSlide,
        on_new = function() self:askNewChat() end,
        on_open = function(path) self:openChatView(path) end,
        on_rename = function(chat) self:renameChat(chat) end,
        on_delete = function(chat) self:deleteChat(chat) end,
        on_settings = function() self:showSettings() end,
        on_close = function() self:closeChats() end,
    }
    self.chats_window = window
    UIManager:show(window, "ui")
end

-- Hold on a chat in the chats window, then trash and Delete inline in its row: removes the file and its sidecar.
function ClaudeChat:deleteChat(chat)
    require("apps/filemanager/filemanager"):deleteFile(chat.path, true)
    if self.chats_window then self.chats_window:reload() end
end

-- Rename changes the title in its state; the file keeps its name and date.
function ClaudeChat:renameChat(chat)
    Keyboard.ask{
        learn = true,
        title = _("Rename chat"),
        icon = "pencil",
        text = chat.title,
        enter = "check",
        onSubmit = function(typed)
            local title = util.trim(typed)
            local state = loadChat(chat.path)
            if title == "" or not state then return end
            state.title = title
            local mtime = lfs.attributes(chat.path, "modification")
            saveChat(chat.path, state)
            lfs.touch(chat.path, mtime, mtime) -- keep its place in the newest-first list
            if self.chats_window then self.chats_window:reload() end
        end,
    }
end

function ClaudeChat:closeChats()
    if not self.chats_window then return end
    UIManager:close(self.chats_window)
    self.chats_window = nil
end

-- An open chat view takes the new text settings when the pane closes.
function ClaudeChat:showSettings()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_claudechat_settings then return end
    end
    UIManager:show(dofile(DIR .. "settings.lua"):new{
        config = config, save = saveConfig,
        models = MODELS, efforts = EFFORTS, default_model = DEFAULT_MODEL, default_effort = DEFAULT_EFFORT,
        text_steps = TEXT_STEPS, text_value = textSetting, show_items = SHOW, shown = shown, shorten = shorten,
        on_opening = editOpening,
        on_relay = function(on_saved) self:editRelay(on_saved) end,
        on_close = function()
            if self.view then self.view:applySettings() end
        end,
    }, "ui")
end

-- Reply length: a short answer, or an in-depth article (Retry and Edit keep it).
local LENGTHS = { { id = "short", text = "Short" }, { id = "long", text = "Article" } }

-- Asks for text on the paper keyboard (multi-line, send key), then calls on_text(text, choice) with the picked
-- model, effort and length; the adjustments foldout in the bar picks them. Starts from text, or else from the last
-- typed question that never got an answer.
function ClaudeChat:prompt(title, on_text, text, choice)
    local cfg = config()
    choice = choice or { model = cfg.model or DEFAULT_MODEL, effort = cfg.effort or DEFAULT_EFFORT }
    Keyboard.ask{
        learn = true,
        title = title,
        icon = "claude",
        text = text or cfg.unsent,
        hint = _("Your question"),
        enter = "send",
        multiline = true,
        choices = {
            { key = "model", label = _("Model"), options = MODELS, value = choice.model },
            { key = "effort", label = _("Effort"), options = EFFORTS, value = choice.effort },
            { key = "length", label = _("Reply"), options = LENGTHS, value = choice.length or "short" },
        },
        onSubmit = function(typed, picked)
            local trimmed = util.trim(typed)
            choice.model, choice.effort = picked.model, picked.effort
            choice.length = picked.length == "long" and "long" or nil
            if trimmed ~= "" then on_text(trimmed, choice) end
        end,
    }
end

function ClaudeChat:askNewChat()
    self:prompt(_("New chat"), function(text, choice) self:startChat(shorten(text, 70), text, nil, choice) end)
end

function ClaudeChat:startChat(title, prompt, label, choice)
    local file = string.format("%s/%s %s.html", chatsDir(), os.date("%Y-%m-%d %H%M"),
        util.getSafeFilename(shorten(title, 40)))
    self:send(file, { title = title, turns = {} }, prompt, label, choice)
end

-- Sends prompt in chat, saves the reply into file and opens it at the new question. choice (model, effort)
-- overrides the defaults for this question only.
function ClaudeChat:send(file, chat, prompt, label, choice)
    startLocalRelay()
    local cfg = config()
    if not cfg.host or not cfg.key then
        Toast.show(_("Not paired with the Mac. On the Mac run:\nrelay.py pair"), { timeout = 6 })
        return
    end
    -- Typed questions (no label) are kept until answered, so a failure, a dismiss or a crash never loses them.
    if not label then
        cfg.unsent = prompt
        saveConfig(cfg)
        G_reader_settings:flush()
    end
    NetworkMgr:runWhenOnline(function()
        self:streamReply(file, chat, prompt, label, cfg, choice)
    end)
end

-- The chat view for file, opened if it is not already up.
function ClaudeChat:showChatView(file, chat)
    if self.view and self.view.file == file then return self.view end
    if self.view then self:closeChatView() end
    local view
    view = ChatView:new{
        chat = chat,
        on_steer = function(id) self:onSteer(id, view) end,
        on_book = function(exchange)
            self:closeChatView()
            self:closeChats()
            self:openChat(file, "t" .. (2 * exchange - 1))
        end,
        on_close = function() self:closeChatView() end,
        on_settings = function() self:showSettings() end,
        on_select = function(action, text) self:askFromView(view, action, text) end,
    }
    view.file = file
    self.view = view
    if view:exchangeCount() > 0 then view:show(view.index) end
    UIManager:show(view, "full")
    return view
end

function ClaudeChat:closeChatView()
    if not self.view then return end
    if self.cancel then self.cancel() end
    UIManager:close(self.view)
    self.view = nil
    if self.chats_window then self.chats_window:reload() end
end

function ClaudeChat:openChatView(file)
    local chat = loadChat(file)
    if not chat then
        require("apps/reader/readerui"):showReader(file)
        return
    end
    self:showChatView(file, chat)
end

-- Fetches the reply in a forked subprocess (the UI never blocks) and shows it live; on the last line saves it.
function ClaudeChat:streamReply(file, chat, prompt, label, cfg, choice)
    choice = choice or {}
    local payload = { prompt = prompt, session_id = chat.session_id,
                      model = choice.model or cfg.model or DEFAULT_MODEL,
                      effort = choice.effort or cfg.effort or DEFAULT_EFFORT, opening = cfg.opening,
                      length = choice.length }
    local pid, fd = ffiutil.runInSubProcess(function(_, write_fd)
        streamFromRelay(cfg, payload, write_fd)
    end, true)
    if not pid then
        self:showSendFailed(_("Could not start the request."), file, chat, prompt, label, choice)
        return
    end
    local view = self:showChatView(file, chat)
    view:beginPending(label or shorten(prompt, 120))
    local tick
    local pending, html, result, ticks = "", "", nil, 0
    local function reap()
        if not ffiutil.isSubProcessDone(pid) then UIManager:scheduleIn(1, reap) end
    end
    local function take(line)
        local ok, obj = pcall(JSON.decode, line)
        if not ok or type(obj) ~= "table" then
            result = { error = T(_("Unreadable answer from the relay:\n%1"), shorten(line, 200)) }
        elseif obj.delta then
            html = html .. obj.delta
        else
            result = obj
        end
    end
    local function stop()
        self.cancel = nil
        UIManager:unschedule(tick)
        ffiutil.terminateSubProcess(pid)
        ffi.C.close(fd)
        reap()
    end
    self.cancel = stop
    tick = function()
        ticks = ticks + 1
        local done = ffiutil.isSubProcessDone(pid)
        pending = pending .. (done and ffiutil.readAllFromFD(fd) or readAvailable(fd))
        for line in pending:gmatch("([^\n]*)\n") do
            take(line)
        end
        pending = pending:match("[^\n]*$")
        if done and pending ~= "" then take(pending) end
        if result and result.html then html = result.html end
        -- "Thinking" gains a dot each second until the first words arrive.
        view:updatePending(html, 1 + math.floor(ticks * LIVE_REFRESH_S))
        if not done and not result then
            UIManager:scheduleIn(LIVE_REFRESH_S, tick)
            return
        end
        if done then
            self.cancel = nil
        else
            stop()
        end
        result = result or { error = _("The connection dropped before Claude finished.") }
        local saved = self:saveReply(result, file, chat, prompt, label, choice)
        view:endPending()
        if not saved and view:exchangeCount() == 0 then self:closeChatView() end
    end
    UIManager:scheduleIn(LIVE_REFRESH_S, tick)
end

-- Saves the reply into the chat; on failure shows why and returns false.
function ClaudeChat:saveReply(res, file, chat, prompt, label, choice)
    if res.error or not res.html then
        self:showSendFailed(tostring(res.error or _("Empty answer.")), file, chat, prompt, label, choice)
        return false
    end
    local done = config()
    done.unsent = nil
    saveConfig(done)
    chat.session_id = res.session_id
    -- Context tokens and window, 5-hour limit used: shown in the chat view's footer.
    chat.usage = res.usage
    table.insert(chat.turns, { role = "user", text = prompt, label = label })
    table.insert(chat.turns, { role = "assistant", html = res.html })
    local saved, err = saveChat(file, chat)
    if not saved then
        Toast.show(T(_("Could not save the chat:\n%1"), tostring(err)), { timeout = 6 })
        return false
    end
    return true
end

function ClaudeChat:showSendFailed(err, file, chat, prompt, label, choice)
    local buttons = {
        { _("Close"), function() end },
        { _("Retry"), function() self:send(file, chat, prompt, label, choice) end },
    }
    if not label then
        table.insert(buttons, 2, { _("Edit"), function()
            self:prompt(_("Edit question"), function(text, picked) self:send(file, chat, text, nil, picked) end,
                prompt, choice)
        end })
    end
    Toast.show(err .. "\n" .. (label and _("Not sent.") or _("Your question is kept.")), { buttons = buttons })
end

function ClaudeChat:openChat(file, anchor)
    local go_to_anchor = function(ui)
        ui.link:onGotoLink({ xpointer = "#" .. anchor }, true)
    end
    if self.ui.document and self.ui.document.file == file then
        self.ui:reloadDocument(nil, true, go_to_anchor)
    elseif self.ui.document then
        self.ui:switchDocument(file, true, go_to_anchor)
    else
        require("apps/reader/readerui"):showReader(file, nil, true, nil, go_to_anchor)
    end
end

-- Continues the open chat, or starts a new one when the open book is not a chat.
function ClaudeChat:continueOrStart(prompt, label, choice)
    local file = self.ui.document.file
    local chat = loadChat(file)
    if chat then
        self:send(file, chat, prompt, label, choice)
        return
    end
    local title = self.ui.doc_props and self.ui.doc_props.display_title or ""
    self:startChat(label, prompt .. (title ~= "" and T("\n\n(From the book \"%1\".)", title) or ""), label, choice)
end

-- From the chat view (view given) or from a claude: link in the open book.
function ClaudeChat:onSteer(id, view)
    local continue = function(prompt, label, choice)
        if view then
            self:send(view.file, view.chat, prompt, label, choice)
        else
            self:continueOrStart(prompt, label, choice)
        end
    end
    if id == "ask" then
        self:prompt(_("Ask"), function(text, choice) continue(text, nil, choice) end)
        return
    end
    if id == "new" then
        self:askNewChat()
        return
    end
    for _, s in ipairs(STEER) do
        if s.id == id then
            continue(s.prompt, s.text)
            return
        end
    end
end

-- claude: links never reach ReaderLink's external-link handling.
function ClaudeChat:catchSteerLinks()
    local link = self.ui.link
    local steerId = function(l)
        local target = type(l) == "table" and (l.xpointer or l.uri or (l.link and l.link.uri)) or ""
        return tostring(target):match("claude:(%a+)")
    end
    local orig_goto = link.onGotoLink
    link.onGotoLink = function(this, l, ...)
        local id = steerId(l)
        if id then
            UIManager:nextTick(function() self:onSteer(id) end)
            return true
        end
        return orig_goto(this, l, ...)
    end
end

function ClaudeChat:askAbout(action, selected, before, after)
    if selected == "" then return end
    local phrase = shorten(selected, 300)
    local prompt = string.format(action.prompt, phrase)
    if before or after then
        prompt = prompt .. T("\n\nIt appears in this passage: \"…%1 %2 %3…\"", before or "", phrase, after or "")
    end
    self:continueOrStart(prompt, string.format(action.label, shorten(selected, 50)))
end

-- Text selected in the chat view: More on that continues the chat, New chat starts one about it.
function ClaudeChat:askFromView(view, action, selected)
    local more
    for _, a in ipairs(LOOKUP) do
        if a.id == "more" then more = a end
    end
    local prompt = string.format(more.prompt, shorten(selected, 300))
    local label = string.format(more.label, shorten(selected, 50))
    if action == "new" then
        self:startChat(label, prompt .. T("\n\n(From my chat \"%1\".)", view.chat.title), label)
    else
        self:send(view.file, view.chat, prompt, label)
    end
end

-- Multi-word selections open the highlight dialog; a single held word opens the dictionary popup.
function ClaudeChat:addHighlightButtons()
    for i, action in ipairs(LOOKUP) do
        self.ui.highlight:addToHighlightDialog("13_claude_" .. i .. "_" .. action.id, function(hl)
            return {
                text = action.text,
                callback = function()
                    local selected = hl.selected_text and hl.selected_text.text or ""
                    local before, after = hl:getSelectedWordContext(25)
                    hl:onClose()
                    self:askAbout(action, selected, before, after)
                end,
            }
        end)
        self.ui.dictionary:addToDictButtons{
            id = "claude_" .. i .. "_" .. action.id, -- ordered pairs: keeps rows in LOOKUP order
            text = action.text,
            conditional = true,
            row_group = i <= 2 and "claude_a" or "claude_b",
            callback = function(lookup)
                local before, after = self.ui.highlight:getSelectedWordContext(25)
                local word = lookup.word or ""
                lookup:onClose()
                self.ui.highlight:clear()
                self:askAbout(action, word, before, after)
            end,
        }
    end
end

return ClaudeChat
