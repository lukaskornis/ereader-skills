-- Simulated e-ink panel for the emulator: the framebuffer is always perfect, so trails and ghosts only show here.
-- Hooks the screen's refresh calls and keeps a separate 8-bit "panel" image that each refresh reaches only after
-- its waveform time, with the waveform's flaws. Time is ui/time, so it follows replay.lua's virtual clock.
-- See panel.md. Emulator only.
local ffi = require("ffi")
local Blitbuffer = require("ffi/blitbuffer")
local time = require("ui/time")

local Panel = {}

-- Aura One, from `ink probe waveform` (koreader-redraw.md, Trails).
Panel.MS = { a2 = 165, ui = 300, flash = 300, wake = 360 }
-- How much of the old panel value each waveform leaves behind.
Panel.KEEP = { a2 = 0.2, ui = 0.06, flash = 0 }
-- Panel pixels further than this from the framebuffer count as residue; a UI ghost stays under it.
Panel.THRESHOLD = 40
local IDLE_MS = 1000
-- Kobo drivers round refresh rects out to this many pixels (framebuffer_mxcfb alignment_constraint).
Panel.ALIGN = 16

-- Which waveform each refresh implementation stands for; nested Imp calls (they chain) are ignored.
local WAVES = {
    refreshA2Imp = "a2", refreshFastImp = "a2",
    refreshUIImp = "ui", refreshNoMergeUIImp = "ui", refreshPartialImp = "ui", refreshNoMergePartialImp = "ui",
    refreshFlashUIImp = "flash", refreshFlashPartialImp = "flash", refreshFullImp = "flash",
}

local function px(bb) return ffi.cast("uint8_t*", bb.data), tonumber(bb.stride) end

local function grey(fb, x, y, w, h)
    local g = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    g:blitFrom(fb, 0, 0, x, y, w, h)
    return g
end

local function overlap(a, b)
    local x0, y0 = math.max(a.x, b.x), math.max(a.y, b.y)
    local x1, y1 = math.min(a.x + a.w, b.x + b.w), math.min(a.y + a.h, b.y + b.h)
    if x1 <= x0 or y1 <= y0 then return nil end
    return { x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

function Panel.attach()
    local screen = require("device").screen
    local fb = screen.bb
    local W, H = fb:getWidth(), fb:getHeight()
    local panel = grey(fb, 0, 0, W, H)
    local pending, real, depth, last_end = {}, {}, 0, 0
    local stats = { a2 = 0, ui = 0, flash = 0, over = 0 }

    -- Pixels inside an op's busy rects were still updating when it was sent: the panel ignores them there.
    local function apply(op)
        local dst, ds = px(panel)
        local src, ss = px(op.img)
        local keep = Panel.KEEP[op.wave]
        for j = 0, op.h - 1 do
            local y = op.y + j
            for i = 0, op.w - 1 do
                local x = op.x + i
                local busy = false
                for _, b in ipairs(op.busy) do
                    if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then busy = true; break end
                end
                if not busy then
                    local new = src[j * ss + i]
                    if op.wave == "a2" then new = new < 128 and 0 or 255 end
                    local old = dst[y * ds + x]
                    dst[y * ds + x] = math.floor(new + (old - new) * keep + 0.5)
                end
            end
        end
        op.img:free()
    end

    local function settle()
        local now = time.to_ms(time.now())
        table.sort(pending, function(a, b) return a.till < b.till end)
        while pending[1] and pending[1].till <= now do apply(table.remove(pending, 1)) end
        return now
    end

    local function submit(wave, x, y, w, h)
        x, y = math.max(0, x), math.max(0, y)
        w, h = math.min(w, W - x), math.min(h, H - y)
        if w <= 0 or h <= 0 then return end
        local now = settle()
        local op = { wave = wave, x = x, y = y, w = w, h = h, img = grey(fb, x, y, w, h), busy = {} }
        -- The driver rounds rects out to ALIGN, so a refresh that only touches a live one still hits its pixels.
        local x0, y0 = x - x % Panel.ALIGN, y - y % Panel.ALIGN
        local wide = { x = x0, y = y0, w = math.ceil((x + w) / Panel.ALIGN) * Panel.ALIGN - x0,
            h = math.ceil((y + h) / Panel.ALIGN) * Panel.ALIGN - y0 }
        for _, p in ipairs(pending) do
            local o = overlap(p, wide)
            if o then table.insert(op.busy, o); stats.over = stats.over + 1 end
        end
        local dur = (wave == "a2" and now - last_end > IDLE_MS) and Panel.MS.wake or Panel.MS[wave]
        op.till = now + dur
        last_end = math.max(last_end, op.till)
        stats[wave] = stats[wave] + 1
        table.insert(pending, op)
    end

    for name, wave in pairs(WAVES) do
        real[name] = rawget(screen, name)
        local f = screen[name]
        screen[name] = function(s, x, y, w, h, d)
            depth = depth + 1
            if depth == 1 then submit(wave, x, y, w, h) end
            local ok, r = pcall(f, s, x, y, w, h, d)
            depth = depth - 1
            if not ok then error(r) end
            return r
        end
    end

    local P = { stats = stats }
    -- Panel pixels that differ from the framebuffer by more than THRESHOLD, after everything due has landed.
    function P.residue()
        settle()
        local now = grey(fb, 0, 0, W, H)
        local a, as = px(panel)
        local b, bs = px(now)
        local n = 0
        for y = 0, H - 1 do
            for x = 0, W - 1 do
                if math.abs(a[y * as + x] - b[y * bs + x]) > Panel.THRESHOLD then n = n + 1 end
            end
        end
        now:free()
        return n
    end
    function P.shot(path)
        settle()
        return panel:writePNG(path)
    end
    function P.detach()
        for name in pairs(WAVES) do screen[name] = real[name] end
        for _, op in ipairs(pending) do op.img:free() end
        panel:free()
    end
    return P
end

return Panel
