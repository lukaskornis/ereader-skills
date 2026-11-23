-- Mac-side checks for the swipe decoder: `luajit paperkit/swipe_test.lua`.
-- The test set is generated: common words from the list, swiped by a seeded model of a finger (each key aimed at
-- with a scatter, corners cut by smoothing, uneven sampling with jitter), the way a thumb on glass varies.
-- Top-1 and top-3 rates over the set must stay above honest floors; decode time is measured.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "paperkit.koplugin/?.lua;" .. package.path
local Keys = require("paper.keys")
local Swipe = require("paper.swipe")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

-- Park-Miller: the test's own seeded random, so the set is the same on every run.
local seed = 4242
local function rnd()
    seed = (seed * 16807) % 2147483647
    return seed / 2147483647
end
local function gauss(s)
    local u, v = math.max(rnd(), 1e-9), rnd()
    return s * math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * v)
end

-- Sliced loading: a slice ends near its budget, and personal words decode before the list is in.
local rows = Keys.new():rows()
Swipe.personal({ koreader = 1 })
local s0 = os.clock()
local done = Swipe.loadSome(0.001)
local slice_ms = (os.clock() - s0) * 1000
check(not done and slice_ms < 3, "a slice stops near its budget: " .. slice_ms .. " ms")
local early = Swipe.new(rows)
local kpts = {}
for ch in ("koreader"):gmatch(".") do
    local c = early.centres[ch]
    kpts[#kpts + 1], kpts[#kpts + 2] = c[1], c[2]
end
check((early:decode(kpts) or {})[1] and early:decode(kpts)[1].word == "koreader", "personal word decodes mid-load")
Swipe.reset()

local t0 = os.clock()
local lex = Swipe.lexicon()
local load_ms = (os.clock() - t0) * 1000
local dec = Swipe.new(rows)

-- Chaikin corner cutting, ends kept: a thumb rounds the turns between keys.
local function smooth(pts, times)
    for _ = 1, times do
        local out = { pts[1], pts[2] }
        for i = 1, #pts / 2 - 1 do
            local ax, ay, bx, by = pts[2 * i - 1], pts[2 * i], pts[2 * i + 1], pts[2 * i + 2]
            out[#out + 1], out[#out + 2] = 0.75 * ax + 0.25 * bx, 0.75 * ay + 0.25 * by
            out[#out + 1], out[#out + 2] = 0.25 * ax + 0.75 * bx, 0.25 * ay + 0.75 * by
        end
        out[#out + 1], out[#out + 2] = pts[#pts - 1], pts[#pts]
        pts = out
    end
    return pts
end

-- A finger's path for word: aim points scattered around each key's centre, rounded, then sampled every
-- 0.08-0.2 keys with a little jitter (touch events don't come evenly).
local function finger(word, scatter)
    local aims, last = {}, nil
    for ch in word:gsub("[^a-z]", ""):gmatch(".") do
        if ch ~= last then
            local c = dec.centres[ch]
            aims[#aims + 1], aims[#aims + 2] = c[1] + gauss(scatter), c[2] + gauss(scatter * 0.8)
            last = ch
        end
    end
    local path = smooth(aims, rnd() < 0.5 and 1 or 2)
    local out = { path[1], path[2] }
    for i = 1, #path / 2 - 1 do
        local ax, ay, bx, by = path[2 * i - 1], path[2 * i], path[2 * i + 1], path[2 * i + 2]
        local d = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
        local t = 0
        while true do
            t = t + (0.08 + 0.12 * rnd()) / math.max(d, 1e-6)
            if t >= 1 then break end
            out[#out + 1], out[#out + 2] = ax + t * (bx - ax) + gauss(0.03), ay + t * (by - ay) + gauss(0.03)
        end
        out[#out + 1], out[#out + 2] = bx, by
    end
    return out
end

-- Words from the 3000 most common, seeded; only those that are a swipe (two different keys or more).
local set, picked = {}, {}
while #set < 400 do
    local i = 1 + math.floor(rnd() * 3000)
    local w = lex.words[i]
    if not picked[w] and dec:template(lex.letters[i]) then
        picked[w] = true
        set[#set + 1] = w
    end
end

local function run(scatter)
    local top1, top3, scored, worst, misses = 0, 0, 0, 0, {}
    local clock = 0
    for _, w in ipairs(set) do
        local pts = finger(w, scatter)
        local s = os.clock()
        local got, n = dec:decode(pts, 3)
        local dt = os.clock() - s
        clock, worst, scored = clock + dt, math.max(worst, dt), scored + (n or 0)
        got = got or {}
        if got[1] and got[1].word == w then top1 = top1 + 1 end
        local hit = false
        for _, g in ipairs(got) do hit = hit or g.word == w end
        if hit then top3 = top3 + 1 elseif #misses < 8 then misses[#misses + 1] = w .. "->" .. (got[1] and got[1].word or "-") end
    end
    return top1 / #set, top3 / #set, clock / #set * 1000, worst * 1000, scored / #set, misses
end

-- The first decodes fill the template cache; time a second pass too (the keyboard keeps its decoder).
local a1, a3, ms, worst, cand, misses = run(0.18)
local b1, b3, ms2, worst2 = run(0.18)
local c1, c3 = run(0.3)
print(("swipe: %d words, list load %.0f ms"):format(#lex.words, load_ms))
print(("  careful (0.18 key): top-1 %.1f%%, top-3 %.1f%%; %.0f candidates; %.2f ms cold, %.2f ms warm (worst %.1f / %.1f)")
    :format(a1 * 100, a3 * 100, cand, ms, ms2, worst, worst2))
print(("  sloppy (0.3 key):   top-1 %.1f%%, top-3 %.1f%%"):format(c1 * 100, c3 * 100))
print("  misses: " .. table.concat(misses, " "))

-- Floors a little under what the set measured, so a regression shows and noise doesn't.
check(a1 >= 0.70, "careful top-1 " .. a1)
check(a3 >= 0.92, "careful top-3 " .. a3)
check(c1 >= 0.58 and c3 >= 0.84, "sloppy top-1 " .. c1 .. ", top-3 " .. c3)
-- Mac LuaJIT is 10-20x the Kobo's speed: keep decodes well under ~50 ms there.
check(ms2 < 1.5 and worst2 < 5, "warm decode ms " .. ms2 .. ", worst " .. worst2)

-- A path that stays on one key is not a swipe.
check(dec:decode({ 4.5, 0.5, 4.6, 0.55, 4.55, 0.6 }) == nil, "a wobble on one key is no swipe")

-- Personal words rank above list words of the same shape, and new words become swipeable.
local function ideal(word)
    local pts = {}
    for ch in word:gmatch(".") do
        local c = dec.centres[ch]
        pts[#pts + 1], pts[#pts + 2] = c[1], c[2]
    end
    return pts
end
local before = dec:decode(ideal("koreader"))
check(not before or before[1].word ~= "koreader", "koreader unknown before learning")
Swipe.learn("koreader")
check(dec:decode(ideal("koreader"))[1].word == "koreader", "learnt word decodes")
-- "its" and "it's" share one path; whichever the list ranks lower comes before its twin once used.
local function place(got, word)
    for i, g in ipairs(got) do if g.word == word then return i end end
    return math.huge
end
local base = dec:decode(ideal("its"))
local low, high = "it's", "its"
if place(base, "its") > place(base, "it's") then low, high = "its", "it's" end
check(place(base, low) <= 3 and place(base, high) <= 3, "its and it's both offered")
Swipe.learn(low)
local after = dec:decode(ideal("its"))
check(place(after, low) < place(after, high), "used word (" .. low .. ") outranks " .. high)
check(not Swipe.learn("x") and not Swipe.learn("abc1"), "non-words not learnt")

if fails == 0 then print("swipe: all passed") else print(fails .. " failed") os.exit(1) end
