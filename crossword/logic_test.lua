-- Mac-side checks for the crossword rules: `luajit crossword/logic_test.lua`.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "crossword.koplugin/?.lua;" .. package.path
local Logic = require("logic")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local PUZZLES = dir .. "crossword.koplugin/puzzles/"
local files = {}
local ls = io.popen('ls "' .. PUZZLES .. '"')
for name in ls:lines() do
    if name:match("%.ipuz$") then files[#files + 1] = name end
end
ls:close()
check(#files >= 6, "fewer than 6 bundled puzzles")

-- A dictionary to prove every answer is a real word (the Mac's word list; skipped where it's missing).
local dict
local words_txt = readFile("/usr/share/dict/words")
if words_txt then
    dict = {}
    for w in words_txt:gmatch("[^\n]+") do dict[w:upper()] = true end
end

local function answer(p, wd)
    local t = {}
    for k, i in ipairs(wd.cells) do t[k] = p.solution[i] end
    return table.concat(t)
end

-- Invariants for every bundled puzzle: it parses, our numbering is the file's, every word has a clue and is
-- a real word of 3+ letters, no answer repeats, and crossings agree (one letter per cell by construction, so
-- each cell must sit in an across and a down word).
local loaded = {}
for _, name in ipairs(files) do
    local p, err = Logic.parseIpuz(readFile(PUZZLES .. name), name)
    check(p, name .. " doesn't parse: " .. tostring(err))
    if p then
        loaded[#loaded + 1] = p
        for i = 1, p.w * p.h do
            check(p.numbers[i] == p.given_numbers[i], name .. " numbering differs at cell " .. i)
        end
        local seen, cover = {}, {}
        for _, wd in ipairs(p.words) do
            local a = answer(p, wd)
            local tag = name .. " " .. wd.num .. wd.dir
            check(wd.clue and #wd.clue > 0, tag .. " has no clue")
            check(#wd.cells >= 3, tag .. " shorter than 3")
            check(not seen[a], tag .. " repeats " .. a)
            check(not dict or dict[a], tag .. " " .. a .. " not in the dictionary")
            seen[a] = true
            for _, i in ipairs(wd.cells) do cover[i] = (cover[i] or 0) + 1 end
        end
        for i = 1, p.w * p.h do
            if p.solution[i] then
                check(p.solution[i]:match("^%u$"), name .. " cell " .. i .. " is not one letter")
                check(cover[i] == 2, name .. " cell " .. i .. " is unchecked")
            end
        end
    end
end

-- ipuz variants: clues as plain strings and objects, cell objects, a null cell, v1's JSONP wrapper, HTML.
local variant = [==[ipuz({"version":"http://ipuz.org/v1","kind":["http://ipuz.org/crossword#1"],
  "dimensions":{"width":3,"height":3},"checksum":["abc"],
  "puzzle":[[{"cell":1,"style":{"shapebg":"circle"}},2,3],[4,0,0],[5,0,null]],
  "solution":[["C","A","T"],["A","XE",{"value":"E"}],["B","E",null]],
  "clues":{"Across":["Feline","<i>Chop</i> &amp; split",{"number":5,"clue":"Honey maker"}],
           "Down:Down":[[1,"Taxi"],["2","Axe"],[3,"Tee"]]}})]==]
local v, verr = Logic.parseIpuz(variant, "v")
check(v, "variant doesn't parse: " .. tostring(verr))
if v then
    local by = {}
    for _, wd in ipairs(v.words) do by[wd.num .. wd.dir] = wd end
    check(v.solution[9] == false, "null cell is not a block")
    check(by["1across"].clue == "Feline", "string clue")
    check(by["4across"].clue == "Chop & split", "html clue: " .. tostring(by["4across"].clue))
    check(by["5across"] and by["5across"].clue == "Honey maker", "object clue")
    check(by["2down"].clue == "Axe", "string number clue")
    check(v.solution[5] == "XE", "rebus kept")
end
check(not Logic.parseIpuz('{"dimensions":{"width":3}}'), "bad file accepted")
check(not Logic.parseIpuz("not json"), "garbage accepted")

-- Golden tape on puzzle 01 (##PRO/#ARIA/TRICK/WIDE#/ODE##): every step's snapshot, so a change in cursor rules
-- shows up here. Steps: letters, "<" backspace, "~" tap the cursor cell, "@n" tap cell n, ">" next clue,
-- "?w"/"?p" check word/puzzle, "!l"/"!w" reveal letter/word, "u" undo.
local p1 = loaded[1]
local g = Logic.new(p1)
local TAPE = {
    { "",    "##[.]../#..../...../....#/...## across" },
    { "P",   "##P[.]./#..../...../....#/...## across" },
    { "RO",  "##PRO/#[.].../...../....#/...## across" },
    { "AXI", "##PRO/#AXI[.]/...../....#/...## across" },
    { "A",   "##PRO/#AXIA/[.]..../....#/...## across" },
    { "~",   "##PRO/#AXIA/[.]..../....#/...## down" },
    { "TWO", "##PRO/#AXIA/T[.].../W...#/O..## across" },
    { "<",   "##PRO/#AXIA/[.]..../W...#/O..## across" },
    { "T",   "##PRO/#AXIA/T[.].../W...#/O..## across" },
    { "@8",  "##PRO/#A[X]IA/T..../W...#/O..## across" },
    { "?w",  "##PRO/#A[x]IA/T..../W...#/O..## across" },
    { "~",   "##PRO/#A[x]IA/T..../W...#/O..## down" },
    { "R",   "##PRO/#ARIA/T.[.]../W...#/O..## down" },
    { "u",   "##PRO/#A[X]IA/T..../W...#/O..## down" },
    { "!w",  "##PRO/#A[R]IA/T.I../W.D.#/O.E## down" },
    { "<",   "##PRO/#A[R]IA/T.I../W.D.#/O.E## down" },
    { ">",   "##PRO/#ARIA/T.I[.]./W.D.#/O.E## down" },
    { "Z",   "##PRO/#ARIA/T.IZ./W.D[.]#/O.E## down" },
    { "?p",  "##PRO/#ARIA/T.Iz./W.D[.]#/O.E## down" },
    { "!l",  "##PRO/#ARIA/T.Iz./W.D[E]#/O.E## down" },
}
local function step(s)
    if s == "" then return end
    if s == "<" then Logic.backspace(g)
    elseif s == "~" then Logic.select(g, g.cursor)
    elseif s:sub(1, 1) == "@" then Logic.select(g, tonumber(s:sub(2)))
    elseif s == ">" then Logic.nextClue(g, 1)
    elseif s == "?w" then Logic.check(g, "word")
    elseif s == "?p" then Logic.check(g, "puzzle")
    elseif s == "!l" then Logic.reveal(g, "letter")
    elseif s == "!w" then Logic.reveal(g, "word")
    elseif s == "u" then Logic.undo(g)
    else for ch in s:gmatch(".") do Logic.type(g, ch) end end
end
for n, t in ipairs(TAPE) do
    step(t[1])
    local snap = Logic.snapshot(g)
    check(snap == t[2], "tape step " .. n .. " '" .. t[1] .. "': " .. snap)
end
check(not g.done, "done too early")

-- Solving puzzle 01 by typing its answers word by word ends it; nothing types after.
g = Logic.new(p1)
for _, wd in ipairs(p1.words) do
    Logic.goWord(g, wd)
    for _, i in ipairs(wd.cells) do
        g.cursor = i
        Logic.type(g, p1.solution[i])
    end
end
check(g.done and Logic.complete(g), "typed solution not complete")
check(#Logic.type(g, "Z") == 0, "typed after done")

-- Undo walks back to an empty grid; reveal and reset are one step each.
for _, p in ipairs(loaded) do
    g = Logic.new(p)
    local seq = "QWERTYUIOPASDFGHJKLZXCVBNM"
    for k = 1, 40 do
        Logic.type(g, seq:sub(k % 26 + 1, k % 26 + 1))
        if k % 7 == 0 then Logic.backspace(g) end
        if k % 11 == 0 then Logic.nextClue(g, -1) end
    end
    Logic.reveal(g, "word")
    Logic.reset(g)
    local filled = 0
    for i = 1, p.w * p.h do if g.entry[i] ~= "" then filled = filled + 1 end end
    check(filled == 0, p.id .. " reset left letters")
    Logic.undo(g)
    -- Save round-trip mid-game: entries, reveals, cursor, direction and undo all survive.
    local s = Logic.serialize(g)
    local back = Logic.deserialize(s, p)
    check(back and Logic.serialize(back) == s, p.id .. " save round-trip")
    while #g.undo > 0 do Logic.undo(g) end
    for i = 1, p.w * p.h do check(g.entry[i] == "" and not g.revealed[i], p.id .. " undo left cell " .. i) end
    if back then
        while #back.undo > 0 do Logic.undo(back) end
        check(Logic.serialize(back):match("^c1|%d+|%d+|([^|]*)") == Logic.serialize(g):match("^c1|%d+|%d+|([^|]*)"),
            p.id .. " restored undo differs")
    end
end
check(not Logic.deserialize("c1|5|5|x", p1), "bad save accepted")
check(not Logic.deserialize(Logic.serialize(Logic.new(loaded[#loaded])), p1), "save for another shape accepted")

if fails == 0 then print("crossword logic OK (" .. #loaded .. " puzzles)") else print(fails .. " failures") os.exit(1) end
