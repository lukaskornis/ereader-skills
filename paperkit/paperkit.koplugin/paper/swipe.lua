--[[
Swipe: gesture typing for the paper keyboard, no KOReader requires (tested on the Mac by paperkit/swipe_test.lua).
A SHARK2-style decoder: the finger's path and each candidate word's ideal path (key centre to key centre) are
resampled to N equidistant points and compared twice, by shape (both centred and scaled to the same size) and by
location (where on the keys it ran), plus how near the path starts and ends to the word's first and last keys;
the distances and the word's frequency make one score.
Candidates are only words whose first and last letters lie near where the path starts and ends, of a fitting
length, so a decode looks at a few hundred words, not the whole list.

Points are in key units: x in key widths from the keyboard's left edge, y in rows from its top, so every key is
a 1 x 1 cell whatever the screen (Keyboard converts pixels).

    local Swipe = require("paper.swipe")
    local dec = Swipe.new(rows)              -- rows: the letters layer, as Keys:rows() gives them
    dec:decode({ x1, y1, x2, y2, ... }, 3)   -- { { word = "hello", score = ... }, ... } best first, or nil
    Swipe.learn("koreader")                  -- personal words rank above the list
    Swipe.personal() / Swipe.personal(map)   -- { [word] = count }, saved by the keyboard in settings

The word list (paper/words/en.txt, most frequent first) loads once: Swipe.loadSome(seconds) in slices (the keyboard),
or all at once with Swipe.lexicon(). A decode before it is done uses the words loaded so far and the personal ones.
]]
local Swipe = {}
Swipe.__index = Swipe

local N = 32
-- Spreads of the shape, location and end-key channels (key units) and the weight of frequency, grid-searched on a
-- synthetic set seeded apart from paperkit/swipe_test.lua's; fields so a tuning run can vary them.
Swipe.SIGMA_SHAPE, Swipe.SIGMA_LOC, Swipe.SIGMA_END, Swipe.PRIOR = 0.08, 0.45, 0.3, 0.7
-- The path's ends must lie this close to a word's first and last keys (key units, centre to point).
local END_REACH = 1.15
-- A word's ideal path may be this much shorter or longer than the finger's (fingers cut corners and overshoot).
local LEN_MIN, LEN_MAX, LEN_SLACK = 0.55, 1.5, 1.0
-- A personal word ranks like a word this high in the list, divided by how often it was used.
local PERSONAL_RANK = 50
local PERSONAL_MAX = 2000

local DIR = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./")
Swipe.WORDS = DIR .. "words/en.txt"

-- The lexicon, shared by every decoder: words in list order, the letters each one's path visits, and buckets of
-- word indices by first and last letter.
local lex
local personal, personal_n = {}, 0

local function lettersOf(word) return (word:gsub("[^a-z]", "")) end

-- Buckets are keyed by the first and last letters' bytes as one number (no string made per word).
local function bucketKey(a, b) return a * 256 + b end

local function addWord(L, word, prior)
    local had = L.index[word]
    if had then
        -- A personal word added before the list reached it keeps the better rank.
        L.prior[had] = math.max(L.prior[had], prior)
        return
    end
    local letters = word:find("'", 1, true) and lettersOf(word) or word
    if #letters < 2 then return end
    local i = #L.words + 1
    L.words[i], L.letters[i], L.prior[i] = word, letters, prior
    L.index[word] = i
    local key = bucketKey(letters:byte(1), letters:byte(-1))
    local b = L.buckets[key]
    if not b then b = {}; L.buckets[key] = b end
    b[#b + 1] = i
end

-- Zipf: a word's probability falls as 1 / rank.
local function rankPrior(rank) return -math.log(rank + 10) end

-- Starts the list: personal words go in at once, list words as loadSome reads them. Decodes use what is there.
local function start(path)
    if lex then return lex end
    lex = { words = {}, letters = {}, prior = {}, index = {}, buckets = {} }
    lex.file, lex.rank = assert(io.open(path or Swipe.WORDS, "r")), 0
    for word, count in pairs(personal) do Swipe.learn(word, count, true) end
    return lex
end

-- Reads list words for about `budget` seconds of CPU (all with nil); true once the whole list is in.
function Swipe.loadSome(budget, path)
    local L = start(path)
    local f = L.file
    if not f then return true end
    local stop = budget and os.clock() + budget
    while true do
        for _ = 1, 200 do
            local word = f:read("*l")
            if not word then
                f:close()
                L.file = nil
                return true
            end
            L.rank = L.rank + 1
            addWord(L, word, rankPrior(L.rank))
        end
        if stop and os.clock() >= stop then return false end
    end
end

-- The whole list, loaded now if it isn't yet (tests; the keyboard loads it in slices).
function Swipe.lexicon(path)
    Swipe.loadSome(nil, path)
    return lex
end

-- The personal words, { [word] = count }; with a map, replaces them (from settings).
function Swipe.personal(map)
    if map == nil then return personal end
    personal, personal_n = {}, 0
    for word, count in pairs(map) do
        if type(word) == "string" and type(count) == "number" then
            personal[word], personal_n = count, personal_n + 1
        end
    end
    if lex then
        for word, count in pairs(personal) do Swipe.learn(word, count, true) end
    end
    return personal
end

local function personalPrior(count) return rankPrior(math.max(1, PERSONAL_RANK / count)) end

-- Counts a word the user typed or accepted; it ranks above list words of its shape from now on.
-- Returns false for something that isn't a word (needs two letters, only letters and apostrophes).
function Swipe.learn(word, count, loading)
    word = word and word:lower()
    if not word or not word:match("^[a-z']+$") or #lettersOf(word) < 2 then return false end
    if not loading then
        if not personal[word] then
            if personal_n >= PERSONAL_MAX then
                -- Full: the least used word goes.
                local low, lowc = nil, math.huge
                for w, c in pairs(personal) do
                    if c < lowc then low, lowc = w, c end
                end
                personal[low], personal_n = nil, personal_n - 1
            end
            personal_n = personal_n + 1
        end
        count = (personal[word] or 0) + (count or 1)
        personal[word] = count
    end
    if lex then
        local i = lex.index[word]
        local prior = personalPrior(count)
        if i then
            lex.prior[i] = math.max(lex.prior[i], prior)
        else
            addWord(lex, word, prior)
        end
    end
    return true
end

-- Drops the loaded list and personal words (tests).
function Swipe.reset()
    if lex and lex.file then lex.file:close() end
    lex, personal, personal_n = nil, {}, 0
end

-- Resamples a flat path { x1, y1, ... } to N equidistant points; returns xs, ys and the path's length.
local function resample(pts, out_x, out_y)
    local n = #pts / 2
    local len = 0
    for i = 1, n - 1 do
        local dx, dy = pts[2 * i + 1] - pts[2 * i - 1], pts[2 * i + 2] - pts[2 * i]
        len = len + math.sqrt(dx * dx + dy * dy)
    end
    local step = len / (N - 1)
    out_x[1], out_y[1] = pts[1], pts[2]
    local k, acc = 2, 0
    local px, py = pts[1], pts[2]
    local i = 2
    while i <= n and k <= N - 1 do
        local qx, qy = pts[2 * i - 1], pts[2 * i]
        local dx, dy = qx - px, qy - py
        local d = math.sqrt(dx * dx + dy * dy)
        if step > 0 and acc + d >= step then
            local t = (step - acc) / d
            px, py = px + t * dx, py + t * dy
            out_x[k], out_y[k] = px, py
            k, acc = k + 1, 0
        else
            acc = acc + d
            px, py = qx, qy
            i = i + 1
        end
    end
    while k <= N do
        out_x[k], out_y[k] = pts[2 * n - 1], pts[2 * n]
        k = k + 1
    end
    return len
end

-- Centred and scaled so the larger side of the bounding box is 1 (a dot stays a dot).
local function normalise(xs, ys, nx, ny)
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    local cx, cy = 0, 0
    for i = 1, N do
        local x, y = xs[i], ys[i]
        cx, cy = cx + x, cy + y
        if x < x0 then x0 = x end
        if x > x1 then x1 = x end
        if y < y0 then y0 = y end
        if y > y1 then y1 = y end
    end
    cx, cy = cx / N, cy / N
    local s = math.max(x1 - x0, y1 - y0)
    s = s > 0 and 1 / s or 1
    for i = 1, N do nx[i], ny[i] = (xs[i] - cx) * s, (ys[i] - cy) * s end
end

-- rows: the letters layer as Keys:rows() gives it ({ kind, ch, w, at } per key); centres in key units.
function Swipe.new(rows)
    local self = setmetatable({ centres = {}, cache = {} }, Swipe)
    for r, row in ipairs(rows) do
        for _, key in ipairs(row) do
            if key.kind == "char" and key.ch:match("^%a$") then
                self.centres[key.ch:lower()] = { key.at + key.w / 2, r - 0.5 }
            end
        end
    end
    self.px, self.py, self.nx, self.ny = {}, {}, {}, {}
    return self
end

-- A word's ideal path: { pts, len } (key centres, a doubled letter once), or false if a letter has no key or the
-- path has no length (every letter on one key). Resampled and normalised (t[1..4]) only once a decode needs it.
function Swipe:template(letters)
    local t = self.cache[letters]
    if t ~= nil then return t end
    local pts, c = {}, self.centres
    local last
    for ch in letters:gmatch(".") do
        local p = c[ch]
        if not p then self.cache[letters] = false; return false end
        if ch ~= last then
            pts[#pts + 1], pts[#pts + 2] = p[1], p[2]
            last = ch
        end
    end
    local len = 0
    for k = 3, #pts - 1, 2 do len = len + math.sqrt((pts[k] - pts[k - 2]) ^ 2 + (pts[k + 1] - pts[k - 1]) ^ 2) end
    t = len > 0 and { pts = pts, len = len } or false
    self.cache[letters] = t
    return t
end

local function shaped(t)
    if not t[1] then
        t[1], t[2], t[3], t[4] = {}, {}, {}, {}
        resample(t.pts, t[1], t[2])
        normalise(t[1], t[2], t[3], t[4])
    end
    return t
end

-- Letters whose keys lie within reach of a point, nearest always included.
function Swipe:near(x, y)
    local out, best, bd = {}, nil, math.huge
    for ch, p in pairs(self.centres) do
        local dx, dy = p[1] - x, p[2] - y
        local d = math.sqrt(dx * dx + dy * dy)
        if d <= END_REACH then out[#out + 1] = ch end
        if d < bd then best, bd = ch, d end
    end
    if #out == 0 then out[1] = best end
    return out
end

-- The best `keep` words for a path (flat points in key units), best first: { word, score }. nil for a path too
-- short to be a swipe. Also returns how many words were scored.
function Swipe:decode(pts, keep)
    keep = keep or 3
    if #pts < 4 then return nil end
    local L = start()
    local px, py, nx, ny = self.px, self.py, self.nx, self.ny
    local len = resample(pts, px, py)
    if len < 0.5 then return nil end
    normalise(px, py, nx, ny)
    local starts = self:near(pts[1], pts[2])
    local ends = self:near(pts[#pts - 1], pts[#pts])
    local lo, hi = len * LEN_MIN - LEN_SLACK, len * LEN_MAX + LEN_SLACK
    local ss, sl = 2 * Swipe.SIGMA_SHAPE ^ 2, 2 * Swipe.SIGMA_LOC ^ 2
    local se, prior_w = 2 * Swipe.SIGMA_END ^ 2, Swipe.PRIOR
    local x0, y0, x1, y1 = pts[1], pts[2], pts[#pts - 1], pts[#pts]
    local top, scored = {}, 0
    for _, a in ipairs(starts) do
        for _, b in ipairs(ends) do
            local bucket = L.buckets[bucketKey(a:byte(), b:byte())]
            if bucket then
                for _, i in ipairs(bucket) do
                    local t = self:template(L.letters[i])
                    if t and t.len >= lo and t.len <= hi then
                        -- Fingers start and lift on the word's first and last keys more precisely than they pass
                        -- the rest; with the frequency that bounds the score, so most words stop here.
                        local tp = t.pts
                        local de = (x0 - tp[1]) ^ 2 + (y0 - tp[2]) ^ 2 + (x1 - tp[#tp - 1]) ^ 2 + (y1 - tp[#tp]) ^ 2
                        local score = prior_w * L.prior[i] - de / se
                        local n = #top
                        if n < keep or score > top[n].score then
                            scored = scored + 1
                            shaped(t)
                            local tx, ty, tnx, tny = t[1], t[2], t[3], t[4]
                            local dl, ds = 0, 0
                            for k = 1, N do
                                local dx, dy = px[k] - tx[k], py[k] - ty[k]
                                dl = dl + math.sqrt(dx * dx + dy * dy)
                                dx, dy = nx[k] - tnx[k], ny[k] - tny[k]
                                ds = ds + math.sqrt(dx * dx + dy * dy)
                            end
                            dl, ds = dl / N, ds / N
                            score = score - ds * ds / ss - dl * dl / sl
                            -- Keep the best few, sorted.
                            n = #top
                            if n < keep or score > top[n].score then
                                local pos = n < keep and n + 1 or n
                                while pos > 1 and top[pos - 1].score < score do
                                    top[pos] = top[pos - 1]
                                    pos = pos - 1
                                end
                                top[pos] = { word = L.words[i], score = score }
                            end
                        end
                    end
                end
            end
        end
    end
    if #top == 0 then return nil, scored end
    return top, scored
end

return Swipe
