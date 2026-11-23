-- Emulator twin of patch-ink-eval.lua, behind `emu eval`, `emu reload` and `emu start`. Installed by `emu` as
-- patches/2-emu-eval.lua in the emulator's own data folder; never put it on a reader.
-- The SDL build has no input fds to hook, so the kick is a file "opened" in KOReader: `open -g -a KOReader.app
-- /tmp/emu-kick.txt` reaches it as an SDL drop-file event without taking focus. Nothing polls.
local Device = require("device")
local UIManager = require("ui/uimanager")
local SDL = require("ffi/SDL3")

-- Matched by name: macOS hands over the resolved /private/tmp path.
local KICK_NAME = "/emu-kick.txt"
local SCRIPT, OUT = "/tmp/emu-eval.lua", "/tmp/emu-eval.out"

local function answer(ok, result)
    local f = io.open(OUT .. ".part", "w")
    f:write(ok and "" or "error: ", tostring(result), "\n")
    f:close()
    os.rename(OUT .. ".part", OUT)
end

-- Code that answers later (a gesture playing in real time) returns EMU.wait() and calls EMU.answer(text) when done.
local WAIT = {}
local function run()
    local ok, result
    local chunk, err = loadfile(SCRIPT)
    if chunk then
        ok, result = pcall(chunk)
    else
        ok, result = false, err
    end
    if ok and result == WAIT then return end
    answer(ok, result)
end

-- macOS clips a window to the display, so the screen is sized apart from it: an Aura One page (1404x1872)
-- stretched into a small hidden window. Same steps as the SDL resize handler, with the size forced.
-- On an 8-bit screen rows must be whole 8-byte words, as the reader's padded stride is, or Glow's
-- refresh diff falls back to plain fast refreshes; 4 px wider is the cost.
local W, H = os.getenv("EMULATE_BB_TYPE") == "BB8" and 1408 or 1404, 1872
local function forceSize()
    local Event = require("ui/event")
    local screen = Device.screen
    if screen:getWidth() == W and screen:getHeight() == H then return end
    screen:_newBB(W, H)
    SDL.w, SDL.h = W, H
    if SDL.texture then SDL.destroyTexture(SDL.texture) end
    SDL.texture = SDL.createTexture(W, H)
    screen.screen_size.w, screen.screen_size.h = W, H
    local size = screen:getSize()
    UIManager:broadcastEvent(Event:new("SetDimensions", size))
    UIManager:broadcastEvent(Event:new("ScreenResize", size))
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance:reinit(FileManager.instance.path, FileManager.instance.focused_file)
    end
end

local input = Device.input
local handleSdlEv = input.handleSdlEv
input.handleSdlEv = function(this, ev)
    if ev.code == SDL.SDL.SDL_EVENT_DROP_FILE and type(ev.value) == "string" and ev.value:sub(-#KICK_NAME) == KICK_NAME then
        UIManager:nextTick(run)
        return
    end
    local result = handleSdlEv(this, ev)
    -- A window resize undoes the forced size, so it is redone after any.
    if ev.code == SDL.SDL.SDL_EVENT_WINDOW_RESIZED then UIManager:nextTick(forceSize) end
    return result
end

local ffi = require("ffi")
pcall(ffi.cdef, "bool SDL_HideWindow(void *window); bool SDL_ShowWindow(void *window);")
-- The flag survives restarts, so a window someone is watching stays up when a session restarts KOReader.
local SHOWN = "/tmp/emu-shown"
EMU = {
    hide = function() os.remove(SHOWN); SDL.SDL.SDL_HideWindow(SDL.screen) end,
    show = function() io.open(SHOWN, "w"):close(); SDL.SDL.SDL_ShowWindow(SDL.screen) end,
    wait = function() return WAIT end,
    answer = function(text) answer(true, text) end,
}

-- Runs once the first screen is up; `emu start` waits for this file instead of sleeping.
UIManager:nextTick(function()
    if not io.open(SHOWN, "r") then SDL.SDL.SDL_HideWindow(SDL.screen) end
    forceSize()
    local f = io.open("/tmp/emu-ready", "w")
    f:close()
end)
