-- Golden tape for Crossword's pen input, on the emulator in virtual time: `./emu test crossword`.
-- Strokes (points in cell units, written here, not taken from the recognizer's templates) go through the page's
-- own gesture handlers on puzzle 10 (WAS##CASE / ART#EATEN / ...); the tape is what each sequence must leave in
-- the grid. Then a 15x15 grid checks the window that follows the current word.
local UIManager = require("ui/uimanager")
local Logic = dofile(EMU_HERE .. "/crossword/crossword.koplugin/logic.lua")
local FM = require("apps/filemanager/filemanager").instance

local KEYS = { "crossword_current", "crossword_progress", "crossword_input", "crossword_solved", "paper_ink_samples" }
local saved = {}
for _, k in ipairs(KEYS) do saved[k] = G_reader_settings:readSetting(k) end
for _, w in ipairs(UIManager._window_stack) do
    if w.widget.is_crossword then UIManager:close(w.widget) end
end
G_reader_settings:saveSetting("crossword_current", "10.ipuz")
G_reader_settings:saveSetting("crossword_progress", {})
G_reader_settings:saveSetting("crossword_input", "pen")
G_reader_settings:delSetting("paper_ink_samples")

local page = FM.crossword:open()
local advance, restore = dofile(EMU_HERE .. "/replay.lua").clock(function() end)
local bb = require("ffi/blitbuffer").new(page.dimen.w, page.dimen.h)

local out, ok = {}, true
local function check(name, cond, got)
    table.insert(out, (cond and "ok   " or "FAIL ") .. name .. " (" .. tostring(got) .. ")")
    ok = ok and cond
end

local function pt(i, u, v)
    local x, y = page:cellXY(i)
    local c = page.layout.cell
    return { x = math.floor(x + u * c), y = math.floor(y + v * c) }
end

-- One stroke: touch, pans through the points, release; no time passes inside a stroke.
local function stroke(i, uv)
    page:paintTo(bb, 0, 0)
    local start = pt(i, uv[1], uv[2])
    page:onTouch(nil, { pos = start })
    for k = 3, #uv - 1, 2 do page:onPan(nil, { pos = pt(i, uv[k], uv[k + 1]), start_pos = start }) end
    page:onPanRelease(nil, { pos = pt(i, uv[#uv - 1], uv[#uv]) })
end

local function ellipse(cx, cy, rx, ry)
    local t = {}
    for a = -90, 270, 20 do
        t[#t + 1] = cx + rx * math.cos(math.rad(a))
        t[#t + 1] = cy + ry * math.sin(math.rad(a))
    end
    return t
end

local SHAPES = {
    W = { { 0.15, 0.2, 0.3, 0.85, 0.5, 0.4, 0.7, 0.85, 0.85, 0.2 } },
    A = { { 0.2, 0.85, 0.5, 0.15, 0.8, 0.85 }, { 0.32, 0.6, 0.68, 0.6 } },
    S = { { 0.75, 0.25, 0.6, 0.15, 0.35, 0.15, 0.25, 0.3, 0.35, 0.45, 0.65, 0.55, 0.75, 0.7, 0.65, 0.85, 0.4, 0.88, 0.25, 0.78 } },
    C = { { 0.78, 0.28, 0.62, 0.15, 0.4, 0.15, 0.25, 0.3, 0.2, 0.5, 0.25, 0.72, 0.42, 0.86, 0.62, 0.86, 0.78, 0.74 } },
    E = { { 0.72, 0.15, 0.28, 0.15, 0.28, 0.85, 0.74, 0.85 }, { 0.28, 0.5, 0.62, 0.5 } },
    -- The stem runs on into the cell below: the middle of the ink still lies in this cell.
    T = { { 0.2, 0.15, 0.8, 0.15 }, { 0.5, 0.15, 0.5, 1.25 } },
    O = { ellipse(0.5, 0.5, 0.3, 0.36) },
    -- Over three cells of a row, seven legs.
    zigzag = { { 0.1, 0.2, 2.9, 0.28, 0.1, 0.36, 2.9, 0.44, 0.1, 0.52, 2.9, 0.6, 0.1, 0.68, 2.9, 0.76 } },
}

-- Strokes 0.1 s apart; no pause after the letter.
local function write(i, shape)
    for _, s in ipairs(SHAPES[shape]) do
        stroke(i, s)
        advance(0.1)
    end
end

local function word(g, cells)
    local t = {}
    for k, i in ipairs(cells) do t[k] = g.entry[i] == "" and "." or g.entry[i] end
    return table.concat(t)
end

local pcall_ok, err = pcall(function()
    local g = page.game
    check("pen is the default and the keys are gone", page.input_mode == "pen" and page.key_grid == nil, page.input_mode)
    check("puzzle 10 is 9x9", g.p.w == 9 and g.p.h == 9, g.p.w)

    -- WAS across cells 1..3, written without pauses: each new cell ends the letter before.
    write(1, "W")
    check("letter not read before the pause", g.entry[1] == "", g.entry[1])
    write(2, "A")
    check("next cell ends the letter", g.entry[1] == "W", g.entry[1])
    write(3, "S")
    advance(0.5)
    check("WAS written across", word(g, { 1, 2, 3 }) == "WAS", word(g, { 1, 2, 3 }))
    check("cursor follows the pen", g.cursor == 3 and g.dir == "across", g.cursor .. g.dir)

    -- CASE (cells 6..9): a two-stroke E last.
    write(6, "C"); write(7, "A"); write(8, "S"); write(9, "E"); advance(0.5)
    check("CASE with a two-stroke E", word(g, { 6, 7, 8, 9 }) == "CASE", word(g, { 6, 7, 8, 9 }))

    -- ART's T (cell 12) with its stem running into the cell below.
    write(12, "T"); advance(0.5)
    check("T spilling down lands in its own cell", g.entry[12] == "T" and g.entry[21] == "", g.entry[12])

    write(1, "zigzag"); advance(0.5)
    check("zigzag over a word erases it", word(g, { 1, 2, 3 }) == "...", word(g, { 1, 2, 3 }))

    -- A tap moves the cursor; a touch that jitters a few pixels is a tap too.
    page:paintTo(bb, 0, 0)
    page:onTap(nil, { pos = pt(14, 0.5, 0.5) })
    check("tap moves the cursor", g.cursor == 14 and g.entry[14] == "", g.cursor)
    page:paintTo(bb, 0, 0)
    page:onTouch(nil, { pos = pt(15, 0.5, 0.5) })
    page:onPan(nil, { pos = pt(15, 0.52, 0.51), start_pos = pt(15, 0.5, 0.5) })
    page:onPanRelease(nil, { pos = pt(15, 0.52, 0.51) })
    advance(0.5)
    check("jittered tap moves the cursor", g.cursor == 15 and g.entry[15] == "", g.cursor)

    -- Correcting a read: hold opens the other readings, a pick replaces the letter and is learnt.
    write(16, "O"); advance(0.5)
    check("O written", g.entry[16] == "O", g.entry[16])
    page:paintTo(bb, 0, 0)
    page:onHold(nil, { pos = pt(16, 0.5, 0.5) })
    check("hold on a written cell opens its readings", page.fix == 16, page.fix)
    page:paintTo(bb, 0, 0)
    page:correct(16, "Q")
    check("pick replaces the letter", g.entry[16] == "Q" and page.fix == nil, g.entry[16])
    check("pick is learnt", #(G_reader_settings:readSetting("paper_ink_samples") or {}) == 1, "samples")
    check("undo takes the pick back", (Logic.undo(g) and g.entry[16] == "O"), g.entry[16])

    -- A 15x15 grid: cells stay at least MIN_CELL, the window follows the current word.
    local rows = {}
    for r = 1, 15 do
        local t = {}
        for c = 1, 15 do t[c] = (r % 4 == 0 and c % 4 == 0) and "#" or "A" end
        rows[r] = t
    end
    local function json(v)
        if type(v) == "table" then
            local t = {}
            for k, x in ipairs(v) do t[k] = json(x) end
            return "[" .. table.concat(t, ",") .. "]"
        end
        return '"' .. v .. '"'
    end
    local p = assert(Logic.parseIpuz('{"version":"http://ipuz.org/v2","kind":["http://ipuz.org/crossword#1"],'
        .. '"dimensions":{"width":15,"height":15},"solution":' .. json(rows) .. ',"clues":{}}', "big"))
    page.game = Logic.new(p)
    page.layout, page.view = nil, { r0 = 0, c0 = 0 }
    page:paintTo(bb, 0, 0)
    local L = page.layout
    check("15x15 cells at least about 8 mm", L.cell >= page.kit:px(30), L.cell .. " px")
    g = page.game
    -- The down word of the last column: hidden in a 14-column window until it is the current word.
    local last
    for _, wd in ipairs(p.words) do
        if wd.dir == "down" and (wd.cells[1] - 1) % 15 == 14 then last = wd end
    end
    page:stepClue(-1)
    Logic.goWord(g, last)
    page:paintTo(bb, 0, 0)
    local x, y = page:cellXY(g.cursor)
    local inside = x >= L.gx and y >= L.gy and x < L.gx + L.gw and y < L.gy + L.gh
    check("window follows the word in the last column", inside and (not L.scroll or page.view.c0 > 0),
        L.vc .. "x" .. L.vr .. " at " .. page.view.r0 .. "," .. page.view.c0)
end)
restore()
bb:free()
UIManager:close(page)
for _, k in ipairs(KEYS) do
    if saved[k] == nil then G_reader_settings:delSetting(k) else G_reader_settings:saveSetting(k, saved[k]) end
end
if not pcall_ok then return "error: " .. tostring(err) end
return (ok and "PASS" or "FAIL") .. "\n" .. table.concat(out, "\n")
