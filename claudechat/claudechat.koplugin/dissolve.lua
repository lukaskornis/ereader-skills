--[[
Dissolve: new text fades in pixel by pixel instead of popping in. Pure logic over 8-bit greyscale buffers, no
KOReader requires, so it runs under plain luajit.

`shown` is what the panel holds, in black and white while a pixel is animating (A2 can't show grey). Each new
target is diffed against `shown`; every pixel whose black/white value differs gets a reveal time from a pen that
moves along the new ink in reading order (line by line, left to right) at a steady speed, plus a delay from a
smooth noise tile, so each letter fizzles in as organic clumps just behind the pen. The pen only speeds up when
it trails the text by more than the lag cap. Animation time is an internal clock that advances at most
MAX_STEP_S per frame, so a stalled frame pauses the pen instead of dumping its pixels at once. A line (a band of
touching rows) that has been quiet for `clean_s` is copied from the target in full grey in one piece, so finished
lines get their anti-aliasing back.
]]
local ffi = require("ffi")
pcall(ffi.cdef, "int memcmp(const void *a, const void *b, size_t n);")

local Dissolve = {}
Dissolve.__index = Dissolve

local INK = 128
-- Rows of white this tall or less still belong to the same line of new ink (gaps inside letters like i, j, ä).
local LINE_GAP = 3
-- Lines are cleaned as bands of rows with no blank row between them, so a paragraph doesn't clean as one block.
local CLEAN_GAP = 0
local MAX_STEP_S = 0.08
local MIN_SWEEP_S = 0.1
local TILE = 128
local TILE_MASK = TILE - 1
-- Lattice cell size and weight per octave; the 1 px octave is the fine grain inside a clump.
local OCTAVES = { { 16, 0.5 }, { 8, 0.3 }, { 4, 0.15 }, { 1, 0.05 } }

local function bw(v)
    return v < INK and 0 or 255
end

-- w, h: buffer size in pixels. first: the page as it is on screen now, as w*h bytes, row pitch `stride`.
-- mode: "dissolve" (pixels fizzle in), "letter" or "word" (each pops in whole when the pen reaches it).
function Dissolve.new(w, h, first, stride, seed, mode)
    assert(w > 0 and h > 0, "dissolve needs a non-empty area")
    local n = w * h
    local self = setmetatable({
        w = w, h = h,
        shown = ffi.new("uint8_t[?]", n),
        target = ffi.new("uint8_t[?]", n),
        pending = ffi.new("uint8_t[?]", n),
        row_pending = ffi.new("int32_t[?]", h),
        row_revealed = ffi.new("double[?]", h),
        queue_idx = ffi.new("int32_t[?]", 4096),
        queue_y = ffi.new("int32_t[?]", 4096),
        queue_t = ffi.new("double[?]", 4096),
        queue_n = 0, queue_cap = 4096,
        rng = seed ~= nil and seed ~= 0 and seed or 1,
        -- Starts above 0: a row_revealed of 0 means untouched.
        clock = 1,
        tail = 0,
        clean_s = 1.3,
        mode = mode or "dissolve",
        -- Letters and words land in their final greys at once (refreshed without A2), so they need no cleaning.
        exact = mode == "letter" or mode == "word",
        col_ink = ffi.new("uint8_t[?]", w),
        col_t = ffi.new("double[?]", w),
    }, Dissolve)
    self.noise = self:noiseTile()
    self:copyIn(self.shown, first, stride)
    ffi.copy(self.target, self.shown, n)
    return self
end

function Dissolve:copyIn(dst, src, stride)
    for y = 0, self.h - 1 do
        ffi.copy(dst + y * self.w, src + y * stride, self.w)
    end
end

-- xorshift32: seedable, so a recorded stream replays to the same frames.
function Dissolve:random()
    local x = self.rng
    x = bit.bxor(x, bit.lshift(x, 13))
    x = bit.bxor(x, bit.rshift(x, 17))
    x = bit.bxor(x, bit.lshift(x, 5))
    self.rng = x
    return (x % 65536) / 65536
end

-- Tileable fractal value noise in 0..1, TILE x TILE.
function Dissolve:noiseTile()
    local tile = ffi.new("float[?]", TILE * TILE)
    for _, octave in ipairs(OCTAVES) do
        local cell, weight = octave[1], octave[2]
        local side = TILE / cell
        local lattice = {}
        for k = 0, side * side - 1 do lattice[k] = self:random() end
        for y = 0, TILE - 1 do
            local gy, fy = math.floor(y / cell), (y % cell) / cell
            local sy = fy * fy * (3 - 2 * fy)
            local y0, y1 = gy * side, ((gy + 1) % side) * side
            for x = 0, TILE - 1 do
                local gx, fx = math.floor(x / cell), (x % cell) / cell
                local sx = fx * fx * (3 - 2 * fx)
                local x1 = (gx + 1) % side
                local top = lattice[y0 + gx] + (lattice[y0 + x1] - lattice[y0 + gx]) * sx
                local bottom = lattice[y1 + gx] + (lattice[y1 + x1] - lattice[y1 + gx]) * sx
                tile[y * TILE + x] = tile[y * TILE + x] + weight * (top + (bottom - top) * sy)
            end
        end
    end
    local lo, hi = math.huge, -math.huge
    for k = 0, TILE * TILE - 1 do
        if tile[k] < lo then lo = tile[k] end
        if tile[k] > hi then hi = tile[k] end
    end
    for k = 0, TILE * TILE - 1 do tile[k] = (tile[k] - lo) / (hi - lo) end
    return tile
end

-- Fills col_t over the band: every column of a piece (a letter, or a word in "word" mode) gets the time the pen
-- reaches the piece's left edge. Pieces are split by blank columns of new ink; a word needs a gap of about a space.
function Dissolve:pieceTimes(b, base, per_px)
    local w, shown, target, pending, ink = self.w, self.shown, self.target, self.pending, self.col_ink
    for x = b.x0, b.x1 do ink[x] = 0 end
    for y = b.y0, b.y1 do
        local row = y * w
        for x = b.x0, b.x1 do
            local i = row + x
            if pending[i] == 0 and bw(target[i]) ~= bw(shown[i]) then ink[x] = 1 end
        end
    end
    local min_gap = self.mode == "word" and math.max(3, math.floor((b.y1 - b.y0 + 1) * 0.18)) or 1
    local t = base + b.x0 * per_px
    local gap = min_gap
    for x = b.x0, b.x1 do
        if ink[x] == 0 then
            gap = gap + 1
        else
            if gap >= min_gap then t = base + x * per_px end
            gap = 0
        end
        self.col_t[x] = t
    end
end

function Dissolve:push(idx, y, t)
    if self.queue_n == self.queue_cap then
        local cap = self.queue_cap * 2
        local qi, qy, qt = ffi.new("int32_t[?]", cap), ffi.new("int32_t[?]", cap), ffi.new("double[?]", cap)
        ffi.copy(qi, self.queue_idx, self.queue_n * 4)
        ffi.copy(qy, self.queue_y, self.queue_n * 4)
        ffi.copy(qt, self.queue_t, self.queue_n * 8)
        self.queue_idx, self.queue_y, self.queue_t, self.queue_cap = qi, qy, qt, cap
    end
    local n = self.queue_n
    self.queue_idx[n], self.queue_y[n], self.queue_t[n] = idx, y, t
    self.queue_n = n + 1
end

-- A new render of the page. Its changed ink is written by the pen at `rate` pixels of line per second, starting
-- where the previous batch ends; each pixel lands up to `span` seconds behind the pen. If the batch would end more
-- than `max_lag` seconds from now, the pen speeds up. Returns the number of pixels scheduled.
function Dissolve:setTarget(src, stride, rate, span, max_lag)
    assert(rate > 0 and span >= 0 and max_lag > MIN_SWEEP_S, "dissolve timings out of range")
    local w, h = self.w, self.h
    local shown, target, pending = self.shown, self.target, self.pending
    local exact = self.exact
    -- Pass 1: rows with new differences, grouped into lines with their x extent. A row the same as in the
    -- last target has nothing new: its differences are already queued.
    local bands = {}
    local band
    local gap = 0
    for y = 0, h - 1 do
        local row = y * w
        local x0, x1 = -1, -1
        if ffi.C.memcmp(target + row, src + y * stride, w) ~= 0 then
            ffi.copy(target + row, src + y * stride, w)
            for x = 0, w - 1 do
                local i = row + x
                if pending[i] == 0 and (exact and target[i] ~= shown[i] or bw(target[i]) ~= bw(shown[i])) then
                    if x0 < 0 then x0 = x end
                    x1 = x
                end
            end
        end
        if x0 >= 0 then
            if band and gap <= LINE_GAP then
                band.y1 = y
                if x0 < band.x0 then band.x0 = x0 end
                if x1 > band.x1 then band.x1 = x1 end
            else
                band = { y0 = y, y1 = y, x0 = x0, x1 = x1 }
                bands[#bands + 1] = band
            end
            gap = 0
        elseif band then
            gap = gap + 1
        end
    end
    if #bands == 0 then return 0 end
    local total = 0
    for _, b in ipairs(bands) do
        b.offset = total
        total = total + (b.x1 - b.x0 + 1)
    end
    local clock = self.clock
    local start = math.min(math.max(clock, self.tail), clock + max_lag - MIN_SWEEP_S)
    local sweep = total / rate
    if start + sweep - clock > max_lag then sweep = clock + max_lag - start end
    self.tail = start + sweep
    -- Pass 2: reveal time from the pixel's place along the lines, delayed by the noise under it, or in "letter"
    -- and "word" mode the time of the pen reaching the letter or word the pixel belongs to.
    local noise = self.noise
    local per_px = sweep / total
    local col_t = self.col_t
    local whole = self.mode ~= "dissolve"
    local count = 0
    for _, b in ipairs(bands) do
        local base = start + (b.offset - b.x0) * per_px
        if whole then self:pieceTimes(b, base, per_px) end
        for y = b.y0, b.y1 do
            local row = y * w
            local noise_row = bit.band(y, TILE_MASK) * TILE
            for x = b.x0, b.x1 do
                local i = row + x
                if pending[i] == 0 and (exact and target[i] ~= shown[i] or bw(target[i]) ~= bw(shown[i])) then
                    pending[i] = 1
                    self.row_pending[y] = self.row_pending[y] + 1
                    local t = whole and col_t[x] or base + x * per_px + noise[noise_row + bit.band(x, TILE_MASK)] * span
                    self:push(i, y, t)
                    count = count + 1
                end
            end
        end
    end
    return count
end

-- Moves the animation clock toward `now` (real seconds) and reveals every pixel due. Returns the box that
-- changed (for an A2 refresh, or a grey one in letter and word mode) or nil, then a list of line boxes turned back to grey (each for a non-flashing
-- refresh) or nil.
function Dissolve:step(now)
    if self.last_now then
        self.clock = self.clock + math.max(0, math.min(now - self.last_now, MAX_STEP_S))
    end
    self.last_now = now
    local clock, w, exact = self.clock, self.w, self.exact
    local shown, target, pending = self.shown, self.target, self.pending
    local row_pending, row_revealed = self.row_pending, self.row_revealed
    local qi, qy, qt = self.queue_idx, self.queue_y, self.queue_t
    local x0, y0, x1, y1 = w, self.h, -1, -1
    local kept = 0
    for k = 0, self.queue_n - 1 do
        local i, y, t = qi[k], qy[k], qt[k]
        if t <= clock then
            pending[i] = 0
            row_pending[y] = row_pending[y] - 1
            if exact then
                shown[i] = target[i]
            else
                shown[i] = bw(target[i])
                row_revealed[y] = clock
            end
            local x = i - y * w
            if x < x0 then x0 = x end
            if x > x1 then x1 = x end
            if y < y0 then y0 = y end
            if y > y1 then y1 = y end
        else
            qi[kept], qy[kept], qt[kept] = i, y, t
            kept = kept + 1
        end
    end
    self.queue_n = kept
    local changed = x1 >= 0 and { x0 = x0, y0 = y0, x1 = x1, y1 = y1 } or nil
    return changed, self:clean(clock - self.clean_s)
end

-- Bands of rows touched by the dissolve, each copied from the target in one piece once every row in it was quiet
-- since `before` and has nothing left to reveal.
function Dissolve:clean(before)
    local w, h = self.w, self.h
    local row_pending, row_revealed = self.row_pending, self.row_revealed
    local cleaned
    local y = 0
    while y < h do
        if row_revealed[y] == 0 and row_pending[y] == 0 then
            y = y + 1
        else
            local y0, last, ready, gap = y, y, true, 0
            while y < h and gap <= CLEAN_GAP do
                if row_revealed[y] == 0 and row_pending[y] == 0 then
                    gap = gap + 1
                else
                    gap, last = 0, y
                    if row_pending[y] > 0 or row_revealed[y] > before then ready = false end
                end
                y = y + 1
            end
            if ready then
                ffi.copy(self.shown + y0 * w, self.target + y0 * w, (last - y0 + 1) * w)
                ffi.fill(row_revealed + y0, (last - y0 + 1) * 8)
                cleaned = cleaned or {}
                cleaned[#cleaned + 1] = { x0 = 0, y0 = y0, x1 = w - 1, y1 = last }
            end
        end
    end
    return cleaned
end

function Dissolve:busy()
    return self.queue_n > 0
end

-- Some revealed row still waits for its greys.
function Dissolve:cleaning()
    for y = 0, self.h - 1 do
        if self.row_revealed[y] > 0 then return true end
    end
    return false
end

-- Everything at once in full grey, for the end of a reply.
function Dissolve:settle()
    ffi.copy(self.shown, self.target, self.w * self.h)
    ffi.fill(self.pending, self.w * self.h)
    ffi.fill(self.row_pending, self.h * 4)
    ffi.fill(self.row_revealed, self.h * 8)
    self.queue_n = 0
end

return Dissolve
