--[[
Dissolve: new text fades in pixel by pixel instead of popping in. Pure logic over 8-bit greyscale buffers, no
KOReader requires, so it runs under plain luajit.

`shown` is what the panel holds, in black and white while a pixel is animating (A2 can't show grey). Each new
target is diffed against `shown`; every pixel whose black/white value differs gets a reveal time: a sweep across
the new ink in reading order (line by line, left to right) plus a random jitter, so letters appear one after
another and each one dissolves in over a few frames. A row that has had no reveal for `clean_s` is copied from
the target in full grey, so finished lines get their anti-aliasing back.
]]
local ffi = require("ffi")
pcall(ffi.cdef, "int memcmp(const void *a, const void *b, size_t n);")

local Dissolve = {}
Dissolve.__index = Dissolve

local INK = 128
-- Rows of white this tall or less still belong to the same line (gaps inside letters like i, j, ä).
local LINE_GAP = 3

local function bw(v)
    return v < INK and 0 or 255
end

-- w, h: buffer size in pixels. first: the page as it is on screen now, as w*h bytes, row pitch `stride`.
function Dissolve.new(w, h, first, stride, seed)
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
        queue_t = ffi.new("double[?]", 4096),
        queue_n = 0, queue_cap = 4096,
        rng = seed or 1,
        tail = 0,
        clean_s = 0.9,
    }, Dissolve)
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

function Dissolve:push(idx, t)
    if self.queue_n == self.queue_cap then
        local cap = self.queue_cap * 2
        local qi, qt = ffi.new("int32_t[?]", cap), ffi.new("double[?]", cap)
        ffi.copy(qi, self.queue_idx, self.queue_n * 4)
        ffi.copy(qt, self.queue_t, self.queue_n * 8)
        self.queue_idx, self.queue_t, self.queue_cap = qi, qt, cap
    end
    self.queue_idx[self.queue_n] = idx
    self.queue_t[self.queue_n] = t
    self.queue_n = self.queue_n + 1
end

-- A new render of the page. Its changed ink starts at `now` (or after the previous sweep, so reading order holds)
-- and sweeps in over `sweep` seconds; each pixel lands up to `span` seconds after its turn.
-- Returns the number of pixels scheduled.
function Dissolve:setTarget(src, stride, now, sweep, span, max_lag)
    local w, h = self.w, self.h
    local shown, target, pending = self.shown, self.target, self.pending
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
                if pending[i] == 0 and bw(target[i]) ~= bw(shown[i]) then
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
    local start = math.max(now, self.tail)
    if start - now > max_lag then start = now + max_lag end
    self.tail = start + sweep
    -- Pass 2: reveal time from the pixel's place along the lines.
    local count = 0
    for _, b in ipairs(bands) do
        for y = b.y0, b.y1 do
            local row = y * w
            for x = b.x0, b.x1 do
                local i = row + x
                if pending[i] == 0 and bw(target[i]) ~= bw(shown[i]) then
                    local along = (b.offset + x - b.x0) / total
                    pending[i] = 1
                    self.row_pending[y] = self.row_pending[y] + 1
                    self:push(i, start + along * sweep + self:random() * span)
                    count = count + 1
                end
            end
        end
    end
    return count
end

local function grow(box, x0, y0, x1, y1)
    if not box then return { x0 = x0, y0 = y0, x1 = x1, y1 = y1 } end
    if x0 < box.x0 then box.x0 = x0 end
    if y0 < box.y0 then box.y0 = y0 end
    if x1 > box.x1 then box.x1 = x1 end
    if y1 > box.y1 then box.y1 = y1 end
    return box
end

-- Reveals every pixel due by `now`. Returns the box that changed (for an A2 refresh) or nil, then the rows
-- turned back to grey (for a non-flashing refresh) or nil.
function Dissolve:step(now)
    local w = self.w
    local shown, target, pending = self.shown, self.target, self.pending
    local qi, qt = self.queue_idx, self.queue_t
    local changed
    local kept = 0
    for k = 0, self.queue_n - 1 do
        local i = qi[k]
        if qt[k] <= now then
            shown[i] = bw(target[i])
            pending[i] = 0
            local y = math.floor(i / w)
            local x = i - y * w
            self.row_pending[y] = self.row_pending[y] - 1
            self.row_revealed[y] = now
            changed = grow(changed, x, y, x, y)
        else
            qi[kept], qt[kept] = i, qt[k]
            kept = kept + 1
        end
    end
    self.queue_n = kept
    return changed, self:clean(now - self.clean_s)
end

-- Rows quiet since `before` with nothing left to reveal get the target's greys.
function Dissolve:clean(before)
    local cleaned
    for y = 0, self.h - 1 do
        local t = self.row_revealed[y]
        if t > 0 and t <= before and self.row_pending[y] == 0 then
            ffi.copy(self.shown + y * self.w, self.target + y * self.w, self.w)
            self.row_revealed[y] = 0
            cleaned = grow(cleaned, 0, y, self.w - 1, y)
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
