-- Records every gesture and key Lukas makes on the reader, with the window it landed on, so tests can replay
-- his real use headless (`ink inputs`, then `emu replay` or replay.lua). Inputs ink drives itself are skipped:
-- ink touches /tmp/ink-driving before and after it injects, and anything within 2 s of that is its own.
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local json = require("json")
local lfs = require("libs/libkoreader-lfs")

local PATH = DataStorage:getDataDir() .. "/inputs.jsonl"
local MAX_BYTES = 2 * 1024 * 1024
local DRIVING = "/tmp/ink-driving"

local function point(p) return p and { x = p.x, y = p.y } or nil end

local function topName()
    local top = UIManager._window_stack[#UIManager._window_stack]
    local w = top and top.widget
    return w and (w.name or w.title or w.id) or nil
end

local function record(ev)
    local driven = lfs.attributes(DRIVING, "modification")
    if driven and os.time() - driven <= 2 then return end
    local line
    local arg = ev.args and ev.args[1]
    if ev.handler == "onGesture" and arg then
        line = { kind = "gesture", ges = arg.ges, pos = point(arg.pos), start_pos = point(arg.start_pos),
            end_pos = point(arg.end_pos), relative = point(arg.relative), direction = arg.direction,
            distance = arg.distance, multiswipe_directions = arg.multiswipe_directions }
    elseif (ev.handler == "onKeyPress" or ev.handler == "onKeyRelease") and arg then
        line = { kind = ev.handler == "onKeyPress" and "key" or "key_release", key = tostring(arg) }
    else
        return
    end
    line.t = os.time()
    line.ms = math.floor(require("ui/time").to_ms(require("ui/time").now()))
    line.window = topName()
    local f = io.open(PATH, "a")
    if not f then return end
    f:write(json.encode(line), "\n")
    local size = f:seek("end")
    f:close()
    if size > MAX_BYTES then os.rename(PATH, PATH .. ".1") end
end

local handle = UIManager.handleInputEvent
function UIManager:handleInputEvent(ev)
    pcall(record, ev)
    return handle(self, ev)
end
