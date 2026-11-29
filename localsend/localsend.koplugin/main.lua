--[[
LocalSend: books arrive from the LocalSend app on a phone or PC, or from another reader, on the same Wi-Fi.
While Wi-Fi is connected a helper process (daemon.lua) answers discovery and takes uploads into the books
folder; it wakes KOReader through a FIFO input device, so nothing here polls. Sending a book goes through
the same helper so a long upload never blocks the UI.
]]
local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local bit = require("bit")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")
local socket = require("socket")
local _ = require("gettext")
local T = require("ffi/util").template
local C = ffi.C
require("ffi/posix_h")
pcall(ffi.cdef, "int mkfifo(const char *path, unsigned int mode);")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local STATE = "/tmp/localsend"
local KICK = STATE .. "/kick"
local EVENTS = STATE .. "/events"
local PEERS = STATE .. "/peers.json"
local CONFIG = STATE .. "/config.json"
local PIDFILE = STATE .. "/pid"
local CONTROL_PORT = 53318
local MSC_RAW, MAGIC = 3, 0x4C534E -- "LSN"
local RECEIVE_KEY, ALIAS_KEY, FINGERPRINT_KEY = "localsend_receive", "localsend_alias", "localsend_fingerprint"

-- Module level: the helper outlives the FileManager and ReaderUI instances that come and go.
local daemon_pid
local events_offset = 0
local current -- the live plugin instance, for event handlers
local send_dialog, send_path, send_status

local function receiving()
    return G_reader_settings:nilOrTrue(RECEIVE_KEY)
end

local function alias()
    local name = G_reader_settings:readSetting(ALIAS_KEY)
    if name then return name end
    return (Device:isKobo() and "Kobo") or (Device:isKindle() and "Kindle") or "E-reader"
end

local function fingerprint()
    local fp = G_reader_settings:readSetting(FINGERPRINT_KEY)
    if fp then return fp end
    local u = assert(io.open("/dev/urandom", "rb"))
    fp = u:read(16):gsub(".", function(c) return string.format("%02x", c:byte()) end)
    u:close()
    G_reader_settings:saveSetting(FINGERPRINT_KEY, fp)
    G_reader_settings:flush()
    return fp
end

local function isDir(path)
    return lfs.attributes(path, "mode") == "directory"
end

-- The folder books land in: the home's Books or documents folder when there is one.
local function inbox()
    local home = G_reader_settings:readSetting("home_dir") or Device.home_dir or lfs.currentdir()
    for _, sub in ipairs({ "/Books", "/documents" }) do
        if isDir(home .. sub) then return home .. sub end
    end
    return home
end

local function alive(pid)
    return pid and C.kill(pid, 0) == 0
end

local function control(line)
    local udp = socket.udp()
    udp:sendto(line, "127.0.0.1", CONTROL_PORT)
    udp:close()
end

local function openKick()
    if Device.input.opened_devices and Device.input.opened_devices[KICK] then return end
    os.remove(KICK)
    if C.mkfifo(KICK, 384) ~= 0 then
        logger.err("localsend: mkfifo failed")
        return
    end
    -- Read-write, so KOReader holds a writer too: the FIFO never hits EOF.
    local fd = C.open(KICK, bit.bor(C.O_RDWR, C.O_NONBLOCK, C.O_CLOEXEC))
    if fd < 0 then
        logger.err("localsend: open kick failed")
        return
    end
    Device.input:fdopen(fd, KICK, "localsend-kick")
    local handleMiscEv = Device.input.handleMiscEv
    Device.input.handleMiscEv = function(this, ev)
        if ev.code == MSC_RAW and ev.value == MAGIC then
            UIManager:nextTick(function() if current then current:readEvents() end end)
            return
        end
        return handleMiscEv(this, ev)
    end
end

-- Kindle firmware drops unknown inbound traffic; other readers have no iptables and skip this.
local function openFirewall()
    if os.execute("command -v iptables >/dev/null 2>&1") ~= 0 then return end
    for _, proto in ipairs({ "tcp", "udp" }) do
        os.execute(string.format("iptables -C INPUT -p %s --dport 53317 -j ACCEPT 2>/dev/null || iptables -I INPUT -p %s --dport 53317 -j ACCEPT", proto, proto))
    end
end

local function stopDaemon()
    if not daemon_pid then
        local f = io.open(PIDFILE, "rb")
        daemon_pid = f and tonumber(f:read("*a"))
        if f then f:close() end
    end
    if alive(daemon_pid) then C.kill(daemon_pid, 15) end
    daemon_pid = nil
    os.remove(PIDFILE)
end

local function startDaemon()
    if alive(daemon_pid) then return end
    stopDaemon() -- one left by an earlier KOReader holds the port
    lfs.mkdir(STATE)
    openKick()
    local cfg = {
        alias = alias(), model = Device.model, fingerprint = fingerprint(), inbox = inbox(), receive = receiving(),
        kick = KICK, magic = MAGIC, events = EVENTS, peers = PEERS, control_port = CONTROL_PORT, parent = C.getpid(),
    }
    local f = io.open(CONFIG, "wb")
    f:write(rapidjson.encode(cfg))
    f:close()
    io.open(EVENTS, "wb"):close()
    events_offset = 0
    openFirewall()
    local p = io.popen(string.format("cd %q && ./luajit %q %q >%q 2>&1 & echo $!",
        lfs.currentdir(), DIR .. "daemon.lua", CONFIG, STATE .. "/daemon.log"))
    daemon_pid = tonumber(p:read("*a"))
    p:close()
    local out = io.open(PIDFILE, "wb")
    out:write(tostring(daemon_pid))
    out:close()
    logger.info("localsend: helper started", daemon_pid, cfg.inbox)
end

local function notify(text)
    Notification:notify(text, Notification.SOURCE_ALWAYS_SHOW)
end

local function title(path)
    return (path:match("([^/]*)$"):gsub("%.[^.]*$", ""))
end

local function refreshLibrary()
    local FileManager = require("apps/filemanager/filemanager")
    local fm = FileManager.instance
    if not fm then return end
    if fm.file_chooser then fm.file_chooser:refreshPath() end
    local shelf = fm.shelf and fm.shelf.widget
    if shelf and shelf.reload then
        shelf:reload()
        UIManager:setDirty(shelf, "ui")
    end
end

local function readPeers()
    local f = io.open(PEERS, "rb")
    if not f then return {} end
    local list = rapidjson.decode(f:read("*a")) or {}
    f:close()
    table.sort(list, function(a, b) return a.alias:lower() < b.alias:lower() end)
    return list
end

local LocalSend = WidgetContainer:extend{
    name = "localsend",
    is_doc_only = false,
}

function LocalSend:init()
    current = self
    if self.ui.menu then self.ui.menu:registerToMainMenu(self) end
    if self.ui.addFileDialogButtons then
        self.ui:addFileDialogButtons("localsend", function(file, is_file)
            if not is_file then return nil end
            return { { text = _("Send nearby…"), callback = function()
                local fm_dialog = self.ui.file_dialog
                if fm_dialog then UIManager:close(fm_dialog) end
                self:showSend(file)
            end } }
        end)
    end
    if NetworkMgr:isWifiOn() and NetworkMgr:isConnected() then
        UIManager:nextTick(startDaemon)
    end
end

function LocalSend:onCloseWidget()
    if current == self then current = nil end
end

function LocalSend:onNetworkConnected()
    stopDaemon() -- a new address needs a fresh multicast membership
    startDaemon()
end

function LocalSend:onNetworkDisconnected()
    stopDaemon()
    if send_dialog then UIManager:close(send_dialog) send_dialog = nil end
end

function LocalSend:readEvents()
    local f = io.open(EVENTS, "rb")
    if not f then return end
    f:seek("set", events_offset)
    local data = f:read("*a")
    f:close()
    local complete = data:match("^(.*\n)") or ""
    events_offset = events_offset + #complete
    for line in complete:gmatch("([^\n]+)") do
        local ev = rapidjson.decode(line)
        if type(ev) == "table" then self:onLocalSendEvent(ev) end
    end
end

function LocalSend:onLocalSendEvent(ev)
    if ev.kind == "incoming" then
        local what = #ev.names == 1 and title(ev.names[1]) or T(_("%1 books"), #ev.names)
        notify(T(_("Receiving %1 from %2"), what, ev.sender))
    elseif ev.kind == "received" then
        notify(T(_("Received %1"), title(ev.path)))
        if ev.last then refreshLibrary() end
    elseif ev.kind == "peers" then
        if send_dialog and not send_status then self:showSend(send_path) end
    elseif ev.kind == "send" then
        self:onSendProgress(ev)
    end
end

function LocalSend:showStatus(text, timeout)
    if send_status then UIManager:close(send_status) end
    send_status = InfoMessage:new{ text = text, timeout = timeout }
    UIManager:show(send_status)
    UIManager:forceRePaint()
end

function LocalSend:onSendProgress(ev)
    if ev.step == "asking" then
        self:showStatus(T(_("Waiting for %1 to accept…"), ev.to))
    elseif ev.step == "progress" then
        self:showStatus(T(_("Sending to %1… %2%"), ev.to, math.floor(ev.frac * 100)))
    else
        local reason = {
            sent = T(_("Sent to %1"), ev.to), declined = T(_("%1 declined"), ev.to),
            busy = T(_("%1 is busy, try again"), ev.to), gone = _("That device is gone"),
            file = _("Can't read the book"), skipped = T(_("%1 already has it"), ev.to),
        }
        self:showStatus(reason[ev.reason] or T(_("Couldn't send to %1"), ev.to or _("the device")), 3)
        send_status = nil
    end
end

function LocalSend:showSend(path)
    if not (NetworkMgr:isWifiOn() and NetworkMgr:isConnected()) then
        NetworkMgr:runWhenConnected(function() self:showSend(path) end)
        return
    end
    local first = send_dialog == nil
    if send_dialog then UIManager:close(send_dialog) end
    send_path = path
    if first then
        startDaemon()
        control("scan")
    end
    local buttons = {}
    for _, p in ipairs(readPeers()) do
        buttons[#buttons + 1] = { { text = p.alias, callback = function()
            UIManager:close(send_dialog)
            send_dialog = nil
            self:showStatus(T(_("Sending to %1…"), p.alias))
            control("send " .. p.fingerprint .. " " .. path)
        end } }
    end
    buttons[#buttons + 1] = { { text = _("Close"), callback = function()
        UIManager:close(send_dialog)
        send_dialog = nil
    end } }
    send_dialog = ButtonDialog:new{
        title = #buttons > 1 and T(_("Send %1 to"), title(path)) or _("Looking for devices…\nOpen LocalSend on the other device."),
        title_align = "center",
        buttons = buttons,
        tap_close_callback = function() send_dialog = nil end,
    }
    UIManager:show(send_dialog)
end

function LocalSend:editAlias(touchmenu)
    local dialog
    dialog = InputDialog:new{
        title = _("Name other devices see"),
        input = alias(),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local name = dialog:getInputText():gsub("^%s+", ""):gsub("%s+$", "")
                UIManager:close(dialog)
                if name == "" then return end
                G_reader_settings:saveSetting(ALIAS_KEY, name)
                if alive(daemon_pid) then
                    stopDaemon()
                    startDaemon()
                end
                if touchmenu then touchmenu:updateItems() end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function LocalSend:addToMainMenu(menu_items)
    menu_items.localsend = {
        text = _("LocalSend"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local items = {
                {
                    text = _("Receive books"),
                    help_text = T(_("While Wi-Fi is on, books sent from LocalSend land in %1."), inbox()),
                    checked_func = receiving,
                    callback = function()
                        G_reader_settings:saveSetting(RECEIVE_KEY, not receiving())
                        control("receive " .. (receiving() and "on" or "off"))
                    end,
                },
                {
                    text_func = function() return T(_("Name: %1"), alias()) end,
                    keep_menu_open = true,
                    callback = function(touchmenu) self:editAlias(touchmenu) end,
                },
            }
            local doc = self.ui.document
            if doc and doc.file then
                table.insert(items, 1, { text = _("Send this book"), callback = function() self:showSend(doc.file) end })
            end
            return items
        end,
    }
end

return LocalSend
