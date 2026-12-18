--[[--
Online: KOReader's Wi-Fi steps (turn on, scan, join, get an address, the "turn on Wi-Fi?" prompt) with its stock
dialogs shown as paper. Every InfoMessage the network code shows becomes words of progress (the caller's status
line, else one kit toast repainted in place), its ConfirmBox and MultiConfirmBox a toast with accent buttons, and its
network list the kit's Networks page.
  Online.whenConnected(fn, status)   NetworkMgr:runWhenConnected
  Online.whenOnline(fn, status)      NetworkMgr:runWhenOnline
  Online.toggle(done, status)        Wi-Fi on or off, as KOReader's toggle (Shelf's Wi-Fi tile, power save)
  Online.run(fn, status)             any other NetworkMgr call
status(text) gets each step ("Turning on Wi-Fi…", "Scanning for networks…") and status(nil) when the steps end;
results and errors ("Connected to network X", "Error connecting to the network") always come as a toast.
--]]--

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local MultiConfirmBox = require("ui/widget/multiconfirmbox")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local Toast = require("paper.toast")

local Online = {}

-- The network code finishes after the call returns (the connectivity check gives up after 45 s), so the mapping
-- stays on until the callback runs or this many seconds pass. Only dialogs shown by KOReader's network modules
-- are mapped, so anything else on screen meanwhile is untouched.
local ARMED_SECONDS = 50

local session = nil

-- Progress words: the caller's line, else one sticky toast repainted in place. Steps nest (KOReader's
-- "Connecting to Wi-Fi…" stays open around "Scanning for networks…"), so the innermost open one shows.
local function showSteps(s)
    local top = s.steps[#s.steps]
    local text = top and tostring(top.text)
    if s.status then return s.status(text) end
    if not text then
        if s.toast then s.toast:close() s.toast = nil end
    elseif s.toast and not s.toast.closed then
        s.toast:set(text)
    else
        s.toast = Toast.show(text, { sticky = true })
    end
end

-- A step's message closed: the next step may follow in the same call, so the words change once the UI is idle.
local function stepEnded(s, w)
    for i, x in ipairs(s.steps) do
        if x == w then
            table.remove(s.steps, i)
            UIManager:nextTick(function()
                if session == s then showSteps(s) end
            end)
            return
        end
    end
end

-- A result or error: a toast of its own; a progress toast gives way to it (they share the spot under the bar).
local function result(s, text, timeout)
    if not s.status and s.toast then s.toast:close() s.toast = nil end
    Toast.show(text, { timeout = timeout })
end

local disarm

-- The answer comes later, so the session stays on for the steps after it; cancel ends it.
local function buttonsOf(s, w)
    local cancel = w.cancel_callback
    local buttons = { { w.cancel_text or "Cancel", function()
        disarm(s)
        if cancel then cancel() end
    end } }
    if getmetatable(w) == ConfirmBox then
        buttons[2] = { w.ok_text or "OK", w.ok_callback }
        return buttons
    end
    if w.choice1_text then buttons[#buttons + 1] = { w.choice1_text, w.choice1_callback } end
    if w.choice2_text and w.choice2_enabled ~= false then buttons[#buttons + 1] = { w.choice2_text, w.choice2_callback } end
    return buttons
end

-- Called from the trampoline below (levels: this, the trampoline, the code that showed w).
local function onShow(w)
    local s = session
    if not s or type(w) ~= "table" then return false end
    local mt = getmetatable(w)
    if mt ~= InfoMessage and mt ~= ConfirmBox and mt ~= MultiConfirmBox then return false end
    local caller = debug.getinfo(3, "S")
    if not (caller and caller.source and caller.source:find("/ui/network/", 1, true)) then return false end
    s.swallowed[w] = true
    if mt ~= InfoMessage then
        s.asked = true
        Toast.show(tostring(w.text), { buttons = buttonsOf(s, w) })
        return true
    end
    local text = tostring(w.text)
    -- Steps end in an ellipsis; anything else is a result or an error.
    if text:find("…", 1, true) or text:find("%.%.%.$") then
        s.steps[#s.steps + 1] = w
        s.shown = true
        showSteps(s)
    else
        result(s, text, w.timeout)
    end
    return true
end

local function onClose(w)
    for _, s in pairs({ session or false, Online.last or false }) do
        if s and s.swallowed[w] then
            s.swallowed[w] = nil
            stepEnded(s, w)
            return true
        end
    end
    return false
end

-- Installed once per KOReader run; a reloaded kit swaps the handlers, not the wrapper.
if not UIManager._paper_online then
    local show, close = UIManager.show, UIManager.close
    UIManager._paper_online = {}
    UIManager.show = function(um, w, ...)
        local h = UIManager._paper_online.show
        if h and h(w) then return end
        return show(um, w, ...)
    end
    UIManager.close = function(um, w, ...)
        local h = UIManager._paper_online.close
        if h and h(w) then return end
        return close(um, w, ...)
    end
end
UIManager._paper_online.show, UIManager._paper_online.close = onShow, onClose

function disarm(s)
    if session ~= s then return end
    session = nil
    -- Messages shown in the session can still be closed afterwards (the connectivity check's "Connecting…").
    Online.last = s
    UIManager:unschedule(s.cap)
    -- The callback runs right after this, so whatever status it sets comes last.
    s.steps = {}
    if s.shown then showSteps(s) end
end

-- Runs fn with the mapping on; returns what fn returns. done ends the session early (the caller's callback ran).
function Online.run(fn, status)
    if session then disarm(session) end
    local s = { status = status, steps = {}, swallowed = setmetatable({}, { __mode = "k" }) }
    s.cap = function() disarm(s) end
    session = s
    UIManager:scheduleIn(ARMED_SECONDS, s.cap)
    -- KOReader's list after a failed or long-press turn-on is the kit's Networks page for this call.
    local MODULE = "ui/widget/networksetting"
    local stock_list = package.loaded[MODULE]
    package.loaded[MODULE] = { new = function(_, o)
        return require("paper.networks"):new{ list = o.network_list, done = o.connect_callback }
    end }
    local res = { pcall(fn, function() disarm(s) end) }
    package.loaded[MODULE] = stock_list
    if not (s.asked or NetworkMgr.pending_connectivity_check or NetworkMgr.pending_connection) then disarm(s) end
    if not res[1] then
        logger.warn("Online:", res[2])
        disarm(s)
        error(res[2], 0)
    end
    return unpack(res, 2)
end

-- The callback's own run ends the session first, so whatever it shows is its own.
local function after(fn)
    return function(done)
        return function(...)
            done()
            return fn(...)
        end
    end
end

function Online.whenConnected(fn, status)
    return Online.run(function(done) return NetworkMgr:runWhenConnected(after(fn)(done)) end, status)
end

function Online.whenOnline(fn, status)
    return Online.run(function(done) return NetworkMgr:runWhenOnline(after(fn)(done)) end, status)
end

function Online.toggle(done, status)
    return Online.run(function(stop)
        local cb = done and after(done)(stop)
        if NetworkMgr:isWifiOn() then return NetworkMgr:toggleWifiOff(cb, true) end
        return NetworkMgr:toggleWifiOn(cb, false, true)
    end, status)
end

return Online
