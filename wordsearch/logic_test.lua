-- Mac-side checks for the word search rules: `luajit wordsearch/logic_test.lua`.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "wordsearch.koplugin/?.lua;" .. package.path
local Logic = require("logic")
local themes = require("words")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

-- Invariant: every theme can fill every board size.
for _, t in ipairs(themes) do
    local fit12, fit8, seen = 0, 0, {}
    for _, w in ipairs(t.words) do
        check(w:match("^[A-Z]+$"), t.name .. " has a bad word " .. w)
        check(not seen[w], t.name .. " repeats " .. w)
        seen[w] = true
        if #w <= 12 then fit12 = fit12 + 1 end
        if #w <= 8 then fit8 = fit8 + 1 end
    end
    check(fit12 >= 22 and fit8 >= 6, t.name .. " is too small")
end

-- Invariants over many seeds: full word count, each word reads out of the grid along a straight
-- or (only when allowed) diagonal line, and a stroke along it snaps to it from either end.
for _, size in ipairs(Logic.SIZES) do
    for _, diag in ipairs({ false, true }) do
        for seed = 1, 300 do
            local g = Logic.generate(themes, size.key, diag, seed)
            local tag = size.key .. (diag and " diag" or "") .. " seed " .. seed
            check(#g.letters == g.n * g.n, tag .. " letter count")
            check(#g.words == size.words, tag .. " placed " .. #g.words .. " of " .. size.words)
            check(#g.bonus == Logic.BONUS, tag .. " bonus " .. #g.bonus)
            local hidden, listed = {}, {}
            for _, w in ipairs(g.words) do hidden[#hidden + 1] = w listed[w.w] = true end
            for _, w in ipairs(g.bonus) do
                hidden[#hidden + 1] = w
                check(not listed[w.w], tag .. " bonus is listed " .. w.w)
            end
            for _, w in ipairs(hidden) do
                local dr, dc = w.r2 - w.r1, w.c2 - w.c1
                check(diag or dr == 0 or dc == 0, tag .. " diagonal in straight mode " .. w.w)
                local steps = math.max(math.abs(dr), math.abs(dc))
                local read = {}
                for k = 0, steps do
                    read[#read + 1] = Logic.letter(g, w.r1 + k * dr / steps, w.c1 + k * dc / steps)
                end
                check(table.concat(read) == w.w, tag .. " reads " .. table.concat(read) .. " not " .. w.w)
                local ax, ay, bx, by = w.c1 - 0.5, w.r1 - 0.5, w.c2 - 0.5, w.r2 - 0.5
                local hit = Logic.snap(g, { { ax, ay }, { bx, by } })
                check(hit == w, tag .. " exact stroke misses " .. w.w)
                hit = Logic.snap(g, { { bx + 0.3, by - 0.3 }, { ax - 0.2, ay + 0.4 } })
                check(hit == w, tag .. " sloppy backward stroke misses " .. w.w)
            end
        end
    end
end

-- Easy-first: over many boards, at least the planned share of words reads left to right or top to
-- bottom, so a board opens with quick finds.
for _, diag in ipairs({ false, true }) do
    local easy, total = 0, 0
    for seed = 1, 300 do
        for _, w in ipairs(Logic.generate(themes, "huge", diag, seed).words) do
            local dr, dc = w.r2 - w.r1, w.c2 - w.c1
            if (dr == 0 and dc > 0) or (dc == 0 and dr > 0) then easy = easy + 1 end
            total = total + 1
        end
    end
    check(easy / total >= Logic.EASY_SHARE - 0.02, "easy share " .. easy / total .. (diag and " diag" or ""))
end

-- Decoys and filler never spell a listed word twice: each reads out of the grid exactly once, counted
-- on every row, column and diagonal read both ways.
local function lines(g)
    local n, out = g.n, {}
    local function walk(r, c, dr, dc)
        local t = {}
        while r >= 1 and r <= n and c >= 1 and c <= n do
            t[#t + 1] = Logic.letter(g, r, c)
            r, c = r + dr, c + dc
        end
        out[#out + 1] = table.concat(t)
        out[#out + 1] = table.concat(t):reverse()
    end
    for i = 1, n do
        walk(i, 1, 0, 1)
        walk(1, i, 1, 0)
        walk(i, 1, 1, 1)
        walk(i, n, 1, -1)
        if i > 1 then
            walk(1, i, 1, 1)
            walk(1, n - i + 1, 1, -1)
        end
    end
    return out
end
for _, size in ipairs(Logic.SIZES) do
    for seed = 1, 200 do
        local g = Logic.generate(themes, size.key, seed % 2 == 0, seed)
        local ls = lines(g)
        local hidden = {}
        for _, w in ipairs(g.words) do hidden[#hidden + 1] = w end
        for _, w in ipairs(g.bonus) do hidden[#hidden + 1] = w end
        for _, w in ipairs(hidden) do
            local count = 0
            for _, l in ipairs(ls) do
                local at = 1
                while true do
                    local s = l:find(w.w, at, true)
                    if not s then break end
                    count, at = count + 1, s + 1
                end
            end
            if w.w == w.w:reverse() then count = count / 2 end
            check(count == 1, size.key .. " seed " .. seed .. " has " .. count .. " of " .. w.w)
        end
    end
end


-- Bending words: invariants over many seeds. Each word reads along its own cells in runs of 2+ letters
-- with only allowed steps, 4+ letter words turn, no word reads twice along any path of neighbours, and
-- a stroke through the cells snaps either way while a straight chord past a far corner does not.
local function readings(g, word, walk)
    local n, count = g.n, 0
    local on = {}
    local function step(r, c, k)
        if k == #word then count = count + 1 return end
        on[(r - 1) * n + c] = true
        for _, d in ipairs(walk) do
            local r2, c2 = r + d[1], c + d[2]
            if r2 >= 1 and r2 <= n and c2 >= 1 and c2 <= n and not on[(r2 - 1) * n + c2]
                and Logic.letter(g, r2, c2) == word:sub(k + 1, k + 1) then
                step(r2, c2, k + 1)
            end
        end
        on[(r - 1) * n + c] = nil
    end
    for r = 1, n do
        for c = 1, n do
            if Logic.letter(g, r, c) == word:sub(1, 1) then step(r, c, 1) end
        end
    end
    return word == word:reverse() and count / 2 or count
end
local STEPS4 = { { 0, 1 }, { 1, 0 }, { 0, -1 }, { -1, 0 } }
local STEPS8 = { { 0, 1 }, { 1, 0 }, { 0, -1 }, { -1, 0 }, { 1, 1 }, { -1, -1 }, { 1, -1 }, { -1, 1 } }
local slowest = 0
for _, size in ipairs(Logic.SIZES) do
    for _, diag in ipairs({ false, true }) do
        for seed = 1, 60 do
            local t0 = os.clock()
            local g = Logic.generate(themes, size.key, diag, seed, nil, true)
            if size.key == "huge" then slowest = math.max(slowest, os.clock() - t0) end
            local tag = "bends " .. size.key .. (diag and " diag" or "") .. " seed " .. seed
            check(g.bends == true, tag .. " not marked")
            check(#g.words == size.words, tag .. " placed " .. #g.words .. " of " .. size.words)
            -- Bent words fill a Small board so tightly that a second bonus word may find no room.
            check(#g.bonus == Logic.BONUS or (size.key == "small" and #g.bonus >= 1), tag .. " bonus " .. #g.bonus)
            local hidden = {}
            for _, w in ipairs(g.words) do hidden[#hidden + 1] = w end
            for _, w in ipairs(g.bonus) do hidden[#hidden + 1] = w end
            for _, w in ipairs(hidden) do
                local p = Logic.cells(w)
                check(#p == 2 * #w.w, tag .. " cell count " .. w.w)
                check((#w.w >= 4) == (w.cells ~= nil), tag .. " bends wrong length " .. w.w)
                local read, seen, turns, run = {}, {}, 0, 1
                for k = 1, #p, 2 do
                    read[#read + 1] = Logic.letter(g, p[k], p[k + 1])
                    local key = p[k] * 100 + p[k + 1]
                    check(not seen[key], tag .. " reuses a cell " .. w.w)
                    seen[key] = true
                    if k > 1 then
                        local dr, dc = p[k] - p[k - 2], p[k + 1] - p[k - 1]
                        check(math.abs(dr) <= 1 and math.abs(dc) <= 1 and (diag or dr == 0 or dc == 0),
                            tag .. " bad step " .. w.w)
                        if k > 3 and (dr ~= p[k - 2] - p[k - 4] or dc ~= p[k - 1] - p[k - 3]) then
                            check(run >= 2, tag .. " short run " .. w.w)
                            check(not (dr == p[k - 4] - p[k - 2] and dc == p[k - 3] - p[k - 1]), tag .. " turns back " .. w.w)
                            turns, run = turns + 1, 1
                        end
                        run = run + 1
                    end
                end
                check(run >= 2, tag .. " short last run " .. w.w)
                check(table.concat(read) == w.w, tag .. " reads " .. table.concat(read) .. " not " .. w.w)
                check(#w.w < 4 or turns >= 1, tag .. " never turns " .. w.w)
                local count = readings(g, w.w, diag and STEPS8 or STEPS4)
                check(count == 1, tag .. " has " .. count .. " of " .. w.w)
                local through = {}
                for k = 1, #p, 2 do through[#through + 1] = { p[k + 1] - 0.5, p[k] - 0.5 } end
                check(Logic.snap(g, through) == w, tag .. " trace misses " .. w.w)
                local back = {}
                for k = #through, 1, -1 do back[#back + 1] = { through[k][1] + 0.2, through[k][2] - 0.2 } end
                check(Logic.snap(g, back) == w, tag .. " backward trace misses " .. w.w)
                local sp = Logic.strokePoints(w, 0)
                check(sp[1][1] == through[1][1] and sp[#sp][2] == through[#through][2], tag .. " line ends " .. w.w)
                if w.cells then
                    local ax, ay, bx, by = through[1][1], through[1][2], through[#through][1], through[#through][2]
                    local far = false
                    for k = 2, #sp - 1 do
                        local dx, dy = bx - ax, by - ay
                        local t = math.max(0, math.min(1, ((sp[k][1] - ax) * dx + (sp[k][2] - ay) * dy) / (dx * dx + dy * dy)))
                        far = far or math.sqrt((sp[k][1] - ax - dx * t) ^ 2 + (sp[k][2] - ay - dy * t) ^ 2) > 1
                    end
                    if far then
                        check(Logic.snap(g, { { ax, ay }, { bx, by } }) ~= w, tag .. " chord snaps " .. w.w)
                    end
                end
            end
        end
    end
end
check(slowest < 0.05, "bends huge board takes " .. slowest .. " s")
print(string.format("slowest bends huge board %.1f ms", slowest * 1000))
local c, d = Logic.generate(themes, "huge", true, 42, nil, true), Logic.generate(themes, "huge", true, 42, nil, true)
check(c.letters == d.letters, "bends seed 42 gives two boards")
check(not Logic.generate(themes, "big", true, 42).bends, "straight board marked bending")

-- Determinism: same seed, same board.
local a, b = Logic.generate(themes, "big", true, 42), Logic.generate(themes, "big", true, 42)
check(a.letters == b.letters and a.theme == b.theme, "seed 42 gives two boards")

-- A tap-sized stroke never snaps; found words never snap again.
local g = Logic.generate(themes, "medium", true, 7)
local w = g.words[1]
check(Logic.snap(g, { { w.c1 - 0.5, w.r1 - 0.5 }, { w.c1 - 0.4, w.r1 - 0.4 } }) == nil, "tap snapped")
for _, x in ipairs(g.words) do x.found = true end
check(Logic.snap(g, { { w.c1 - 0.5, w.r1 - 0.5 }, { w.c2 - 0.5, w.r2 - 0.5 } }) == nil, "found word snapped again")
check(Logic.remaining(g) == 0, "remaining after all found")
local b = g.bonus[1]
local hit, is_bonus = Logic.snap(g, { { b.c1 - 0.5, b.r1 - 0.5 }, { b.c2 - 0.5, b.r2 - 0.5 } })
check(hit == b and is_bonus, "bonus word did not snap as bonus")
b.found = true
check(Logic.bonusFound(g) == 1 and Logic.remaining(g) == 0, "bonus count")
g.bonus = nil
check(Logic.bonusFound(g) == 0 and Logic.snap(g, { { 0.5, 0.5 }, { 3.5, 0.5 } }) == nil, "save without bonus")

-- Fitted strokes: a wobbly, overshooting, backwards stroke keeps its ends on the word's ends and
-- never wanders further than MAX_WOBBLE off the word's line.
g = Logic.generate(themes, "big", true, 11)
for _, w in ipairs(g.words) do
    local ax, ay, bx, by = w.c1 - 0.5, w.r1 - 0.5, w.c2 - 0.5, w.r2 - 0.5
    local dx, dy = bx - ax, by - ay
    local len = math.sqrt(dx * dx + dy * dy)
    local pts = {}
    for k = 0, 40 do
        local t = 1.15 - 1.3 * k / 40
        local wob = 0.9 * math.sin(k * 0.7)
        pts[#pts + 1] = { ax + dx * t - dy / len * wob, ay + dy * t + dx / len * wob }
    end
    w.path = Logic.fitStroke(pts, w)
    check(w.path and #w.path <= 48, w.w .. " path size")
    check(w.path[1] == 0 and w.path[#w.path - 1] == 1, w.w .. " path ends not on word ends")
    local sp = Logic.strokePoints(w, 0)
    for _, p in ipairs(sp) do
        local off = math.abs((p[1] - ax) * dy - (p[2] - ay) * dx) / len
        check(off <= Logic.MAX_WOBBLE + 1e-3, w.w .. " wanders " .. off)
    end
    check(math.abs(sp[1][1] - ax) < 0.3 and math.abs(sp[#sp][1] - bx) < 0.3, w.w .. " path flipped")
end
check(Logic.fitStroke({ { 1, 1 }, { 1.1, 1.1 } }, g.words[1]) == nil, "dot made a path")

print(fails == 0 and "PASS" or ("FAILED " .. fails))
os.exit(fails == 0 and 0 or 1)
