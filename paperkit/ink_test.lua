-- Mac-side checks for the handwriting recognizer: `luajit paperkit/ink_test.lua`.
-- The test set is generated: each built-in template, and a separate set of hand-like polylines written here (not
-- the templates), drawn many times with seeded random distortions (slant, aspect, shear, wobble, jitter, trimmed
-- ends, reversed and reordered strokes), the way a finger on glass varies.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "paperkit.koplugin/?.lua;" .. package.path
local Ink = require("paper.ink")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

-- Park-Miller: the test's own seeded random, so the set is the same on every run.
local seed = 12345
local function rnd()
    seed = (seed * 16807) % 2147483647
    return seed / 2147483647
end
local function between(a, b) return a + (b - a) * rnd() end

-- Hand-like digits: straight-segment polylines in the 60 x 100 box, written apart from the templates.
local HAND = {
    { "0", { { 30, 0, 6, 30, 8, 76, 30, 100, 54, 74, 54, 24, 30, 0 } } },
    { "1", { { 36, 0, 28, 100 } } },
    { "2", { { 8, 20, 20, 4, 42, 2, 54, 16, 50, 40, 8, 98, 58, 96 } } },
    { "3", { { 6, 8, 30, 0, 52, 12, 48, 36, 26, 48, 52, 58, 56, 80, 36, 98, 6, 90 } } },
    { "4", { { 30, 0, 4, 58, 56, 58 }, { 40, 22, 40, 100 } } },
    { "5", { { 50, 0, 14, 0, 10, 40, 36, 36, 54, 56, 52, 84, 30, 98, 4, 90 } } },
    { "6", { { 44, 0, 18, 24, 6, 60, 10, 90, 30, 100, 50, 86, 50, 64, 30, 54, 8, 66 } } },
    { "7", { { 2, 4, 54, 4, 40, 40, 30, 100 } } },
    { "8", { { 50, 12, 30, 0, 10, 12, 14, 34, 46, 60, 50, 84, 30, 100, 8, 86, 14, 62, 44, 38, 48, 16 } } },
    { "9", { { 50, 20, 30, 2, 8, 14, 10, 38, 32, 46, 50, 30, 50, 20, 48, 100 } } },
}

-- Points every ~2 units along a stroke, so jitter and wobble act on a finger-like trace.
local function densify(s)
    local out = { s[1], s[2] }
    for j = 3, #s - 1, 2 do
        local x0, y0, x1, y1 = s[j - 2], s[j - 1], s[j], s[j + 1]
        local n = math.max(1, math.floor(math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2) / 2))
        for i = 1, n do
            out[#out + 1] = x0 + (x1 - x0) * i / n
            out[#out + 1] = y0 + (y1 - y0) * i / n
        end
    end
    return out
end

local function distort(strokes)
    local rot = math.rad(between(-12, 12))
    local sx, sy = between(0.8, 1.2), between(0.85, 1.15)
    local shear = between(-0.15, 0.15)
    local cr, sr = math.cos(rot), math.sin(rot)
    local out = {}
    for _, s in ipairs(strokes) do
        local d = densify(s)
        local np = #d / 2
        -- Trim up to 6% at either end: a finger lands late or lifts early.
        local a = 1 + math.floor(np * between(0, 0.06))
        local b = np - math.floor(np * between(0, 0.06))
        local amp, freq, phase = between(0, 3), between(1, 3), between(0, 6.28)
        local t = {}
        for i = a, b do
            local x, y = d[2 * i - 1] - 30, d[2 * i] - 50
            local w = amp * math.sin(freq * 6.28 * (i - a) / math.max(1, b - a) + phase)
            x, y = x + w + between(-1.5, 1.5), y + w * 0.5 + between(-1.5, 1.5)
            x, y = (x + shear * y) * sx, y * sy
            t[#t + 1] = 200 + 3 * (x * cr - y * sr)
            t[#t + 1] = 300 + 3 * (x * sr + y * cr)
        end
        if rnd() < 0.3 then
            local r = {}
            for i = #t - 1, 1, -2 do r[#r + 1] = t[i]; r[#r + 1] = t[i + 1] end
            t = r
        end
        table.insert(out, t)
    end
    if #out > 1 and rnd() < 0.5 then out[1], out[#out] = out[#out], out[1] end
    return out
end

local rec = Ink.new{ templates = Ink.digits() }
local DIGITS = {}
for d = 0, 9 do DIGITS[tostring(d)] = true end

local PER = 40
local function run(set, name, r_, allow)
    r_, allow = r_ or rec, allow or DIGITS
    local right, total, rejected, worst = 0, 0, 0, 0
    local confusion = {}
    local t0 = os.clock()
    for _, item in ipairs(set) do
        for _ = 1, PER do
            local s0 = os.clock()
            local r = r_:recognize(distort(item[2]), allow)
            worst = math.max(worst, os.clock() - s0)
            total = total + 1
            if r.label == item[1] then right = right + 1 end
            if not r.label then rejected = rejected + 1 end
            local key = item[1] .. ">" .. tostring(r.best)
            confusion[key] = (confusion[key] or 0) + 1
        end
    end
    local ms = (os.clock() - t0) * 1000 / total
    print(string.format("%-9s %5.1f%% right  %4.1f%% rejected  %5.2f ms/read  worst %5.2f ms  (%d reads)",
        name, 100 * right / total, 100 * rejected / total, ms, worst * 1000, total))
    return right / total, confusion, ms
end

local acc_t, conf_t, ms = run(Ink.digits(), "templates")
local acc_h, conf_h = run(HAND, "hand")
check(acc_t >= 0.97, "template variants under 97%: " .. acc_t)
check(acc_h >= 0.90, "hand-like set under 90%: " .. acc_h)

-- The pairs a finger mixes up most: each read as the other at most 3% of the time, in both sets.
local samples = {}
for _, t in ipairs(Ink.digits()) do samples[t[1]] = (samples[t[1]] or 0) + PER end
for _, t in ipairs(HAND) do samples[t[1]] = samples[t[1]] + PER end
for _, pair in ipairs({ { "1", "7" }, { "4", "9" }, { "5", "6" }, { "3", "8" } }) do
    for _, ab in ipairs({ { pair[1], pair[2] }, { pair[2], pair[1] } }) do
        local key = ab[1] .. ">" .. ab[2]
        local n = (conf_t[key] or 0) + (conf_h[key] or 0)
        local rate = n / samples[ab[1]]
        print(string.format("confusion %s as %s: %4.1f%%", ab[1], ab[2], 100 * rate))
        check(rate <= 0.03, "confusion " .. key .. " " .. rate)
    end
end

-- Random scrawls (a few random-walk strokes) should mostly be rejected, not read as a digit.
local accepted = 0
for _ = 1, 200 do
    local strokes = {}
    for _ = 1, 1 + math.floor(rnd() * 3) do
        local s, x, y = {}, between(0, 60), between(0, 100)
        for _ = 1, 3 + math.floor(rnd() * 5) do
            s[#s + 1], s[#s + 2] = x, y
            x, y = between(0, 60), between(0, 100)
        end
        s[#s + 1], s[#s + 2] = x, y
        table.insert(strokes, s)
    end
    if rec:recognize(strokes, DIGITS).label then accepted = accepted + 1 end
end
print(string.format("scrawls   %4.1f%% accepted as a digit", 100 * accepted / 200))
check(accepted / 200 <= 0.5, "too many scrawls accepted: " .. accepted)

-- Scribbles erase; no digit counts as one.
local zig = 0
for _ = 1, 100 do
    local s, w, h = {}, between(40, 80), between(20, 80)
    local n = 4 + math.floor(rnd() * 5)
    for i = 0, n do
        s[#s + 1] = (i % 2 == 0) and between(0, 8) or w - between(0, 8)
        s[#s + 1] = h * i / n + between(-3, 3)
    end
    if Ink.isScribble({ densify(s) }) then zig = zig + 1 end
end
local digit_scribbles = 0
for _, set in ipairs({ Ink.digits(), HAND }) do
    for _, item in ipairs(set) do
        for _ = 1, PER do
            if Ink.isScribble(distort(item[2])) then digit_scribbles = digit_scribbles + 1 end
        end
    end
end
print(string.format("scribble  %d/100 zigzags erase, %d digits taken for a scribble", zig, digit_scribbles))
check(zig >= 95, "zigzags missed: " .. (100 - zig))
check(digit_scribbles == 0, "digits read as scribbles: " .. digit_scribbles)

-- Personal samples: an odd 7 (an L turned over) reads as 7 once taught, and survives a save round-trip.
local odd = { { 4, 2, 56, 2, 56, 100 } }
local learner = Ink.new{ templates = Ink.digits() }
learner:add("7", odd)
local again = Ink.new{ templates = Ink.digits(), samples = learner:samples() }
local read7 = 0
for _ = 1, 10 do
    if again:recognize(distort(odd), DIGITS).label == "7" then read7 = read7 + 1 end
end
check(read7 >= 8, "taught sample not read back after save: " .. read7 .. "/10")
for _ = 1, Ink.MAX_SAMPLES + 2 do again:add("7", odd) end
check(#again:samples() == Ink.MAX_SAMPLES, "samples per label not capped: " .. #again:samples())

-- Labels outside `allow` are never returned (Sudoku has no 0).
local no_zero = {}
for d = 1, 9 do no_zero[tostring(d)] = true end
check(rec:recognize(Ink.digits()[1][2], no_zero).best ~= "0", "allow set ignored")

print(string.format("timing    %.2f ms per read on this Mac; at 10-20x slower about %.0f-%.0f ms on the Kobo", ms, ms * 10, ms * 20))

-- Letters: the same distortions over the A-Z templates and a separate hand-like set (straight-segment
-- polylines in a 70 x 100 box, written apart from the templates), read against letters only.
local LETTERS = Ink.set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
local HAND_LETTERS = {
    { "A", { { 4, 98, 22, 40, 34, 2, 48, 44, 66, 100 }, { 16, 64, 54, 66 } } },
    { "B", { { 12, 100, 12, 2, 40, 2, 54, 12, 54, 34, 38, 48, 12, 50 }, { 12, 50, 46, 50, 62, 64, 60, 88, 42, 100, 12, 100 } } },
    { "C", { { 62, 14, 46, 2, 24, 4, 8, 24, 4, 56, 12, 84, 32, 100, 52, 98, 66, 84 } } },
    { "D", { { 10, 2, 10, 100 }, { 10, 2, 38, 4, 60, 22, 66, 52, 58, 80, 36, 98, 10, 100 } } },
    { "E", { { 60, 2, 10, 2, 10, 100, 62, 98 }, { 12, 50, 46, 48 } } },
    { "F", { { 10, 100, 10, 2, 62, 2 }, { 10, 46, 46, 46 } } },
    { "G", { { 64, 16, 46, 2, 24, 4, 8, 26, 6, 60, 16, 86, 36, 100, 58, 94, 70, 74, 70, 56, 46, 56 } } },
    { "H", { { 10, 0, 12, 100 }, { 60, 0, 58, 100 }, { 12, 52, 58, 48 } } },
    { "I", { { 22, 0, 20, 100 } } },
    { "J", { { 50, 0, 50, 70, 44, 90, 30, 100, 14, 94, 8, 78 } } },
    { "K", { { 12, 0, 12, 100 }, { 58, 2, 14, 54 }, { 26, 44, 62, 100 } } },
    { "L", { { 12, 0, 10, 98, 62, 100 } } },
    { "M", { { 4, 100, 8, 2, 38, 64, 68, 2, 74, 100 } } },
    { "N", { { 10, 100, 12, 0, 58, 98, 62, 0 } } },
    { "O", { { 36, 0, 12, 12, 2, 46, 10, 82, 36, 100, 60, 86, 70, 50, 60, 14, 36, 0 } } },
    { "P", { { 12, 100, 12, 0, 44, 2, 58, 14, 56, 36, 40, 48, 12, 50 } } },
    { "Q", { { 36, 0, 12, 12, 2, 46, 10, 82, 36, 100, 60, 86, 70, 50, 60, 14, 36, 0 }, { 44, 72, 72, 98 } } },
    { "R", { { 12, 100, 12, 0, 44, 2, 58, 14, 56, 36, 40, 48, 12, 50, 60, 100 } } },
    { "S", { { 60, 12, 44, 0, 20, 2, 8, 18, 14, 38, 50, 56, 62, 76, 52, 96, 26, 100, 6, 86 } } },
    { "T", { { 2, 2, 68, 0 }, { 36, 0, 34, 100 } } },
    { "U", { { 10, 0, 10, 70, 22, 94, 38, 100, 54, 92, 62, 70, 62, 0 } } },
    { "V", { { 2, 0, 36, 100, 68, 2 } } },
    { "W", { { 0, 0, 16, 100, 38, 26, 60, 100, 78, 0 } } },
    { "X", { { 6, 2, 62, 98 }, { 62, 0, 8, 100 } } },
    { "Y", { { 4, 0, 34, 48, 64, 0 }, { 34, 48, 36, 100 } } },
    { "Z", { { 6, 2, 64, 2, 6, 98, 66, 98 } } },
}
local lrec = Ink.new{ templates = Ink.letters(), labels = LETTERS }
local lacc_t, lconf_t, lms = run(Ink.letters(), "letters", lrec, LETTERS)
local lacc_h, lconf_h = run(HAND_LETTERS, "hand A-Z", lrec, LETTERS)
check(lacc_t >= 0.95, "letter template variants under 95%: " .. lacc_t)
check(lacc_h >= 0.90, "hand-like letters under 90%: " .. lacc_h)
local lsamples = {}
for _, set in ipairs({ Ink.letters(), HAND_LETTERS }) do
    for _, t in ipairs(set) do lsamples[t[1]] = (lsamples[t[1]] or 0) + PER end
end
local worst_pair, worst_rate = "", 0
for _, group in ipairs({ "ODQ", "UV", "CG", "ITL", "EF", "MNW", "PRB", "SZ", "HN", "KX" }) do
    for a in group:gmatch(".") do
        for b in group:gmatch(".") do
            if a ~= b then
                local key = a .. ">" .. b
                local rate = ((lconf_t[key] or 0) + (lconf_h[key] or 0)) / lsamples[a]
                if rate > worst_rate then worst_pair, worst_rate = key, rate end
                check(rate <= 0.08, "letter confusion " .. key .. " " .. rate)
            end
        end
    end
end
print(string.format("confusion worst hard letter pair %s: %4.1f%%", worst_pair, 100 * worst_rate))
local lzig = 0
for _, set in ipairs({ Ink.letters(), HAND_LETTERS }) do
    for _, item in ipairs(set) do
        for _ = 1, PER do
            if Ink.isScribble(distort(item[2]), Ink.SCRIBBLE_TURNS_LETTERS) then lzig = lzig + 1 end
        end
    end
end
print(string.format("scribble  %d letters taken for a scribble", lzig))
check(lzig == 0, "letters read as scribbles: " .. lzig)
-- The reader's own label set holds: a digit sample never answers in a letter grid, nor a letter in Sudoku.
local mixed = Ink.new{ templates = Ink.letters(), labels = LETTERS }
mixed:add("7", { { 4, 2, 56, 2, 22, 100 } })
check(mixed:recognize({ { 4, 2, 56, 2, 22, 100 } }).best ~= "7", "label set ignored")
check(#mixed:samples() == 1, "foreign samples dropped from the save")
print(string.format("timing    letters %.2f ms per read on this Mac (%d templates); about %.0f-%.0f ms on the Kobo",
    lms, #Ink.letters(), lms * 10, lms * 20))
check(lms * 20 <= 50, "letter read over 50 ms at 20x")
if fails > 0 then
    print(fails .. " failed")
    os.exit(1)
end
print("ok")
