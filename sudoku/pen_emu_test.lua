-- Golden tape for Sudoku's pen input, on the emulator in virtual time: `./emu test sudoku`.
-- Strokes (points in cell units, written here, not taken from the recognizer's templates) go through the page's
-- own gesture handlers; the tape is what each sequence must leave on the board.
local UIManager = require("ui/uimanager")
local Logic = dofile(EMU_HERE .. "/sudoku/sudoku.koplugin/logic.lua")
local FM = require("apps/filemanager/filemanager").instance

local KEYS = { "sudoku_game", "sudoku_input", "paper_ink_samples" }
local saved = {}
for _, k in ipairs(KEYS) do saved[k] = G_reader_settings:readSetting(k) end
G_reader_settings:saveSetting("sudoku_input", "pen")
G_reader_settings:saveSetting("sudoku_game", Logic.serialize(Logic.new("easy", 1)))
G_reader_settings:delSetting("paper_ink_samples")

local page = FM.sudoku:open()
local advance, restore = dofile(EMU_HERE .. "/replay.lua").clock(function() end)
local bb = require("ffi/blitbuffer").new(page.dimen.w, page.dimen.h)

local out, ok = {}, true
local function check(name, cond, got)
    table.insert(out, (cond and "ok   " or "FAIL ") .. name .. " (" .. tostring(got) .. ")")
    ok = ok and cond
end

local function pt(i, u, v)
    local L = page.layout
    return { x = math.floor(L.gx + ((i - 1) % 9 + u) * L.cell), y = math.floor(L.gy + (math.floor((i - 1) / 9) + v) * L.cell) }
end

-- One stroke: touch, pans through the points, release; no time passes inside a stroke.
local function stroke(i, uv)
    page:paintTo(bb, 0, 0)
    local start = pt(i, uv[1], uv[2])
    page:onTouch(nil, { pos = start })
    for k = 3, #uv - 1, 2 do page:onPan(nil, { pos = pt(i, uv[k], uv[k + 1]), start_pos = start }) end
    page:onPanRelease(nil, { pos = pt(i, uv[#uv - 1], uv[#uv]) })
end

local SHAPES = {
    seven = { { 0.25, 0.2, 0.75, 0.2, 0.42, 0.85 } },
    four = { { 0.45, 0.15, 0.22, 0.6, 0.78, 0.6 }, { 0.6, 0.35, 0.6, 0.88 } },
    -- Starts in the cell above: the middle of the ink still lies in this cell.
    one = { { 0.5, -0.3, 0.48, 0.8 } },
    three = { { 0.25, 0.2, 0.5, 0.12, 0.72, 0.25, 0.65, 0.42, 0.45, 0.5, 0.7, 0.6, 0.72, 0.78, 0.5, 0.88, 0.25, 0.8 } },
    two = { { 0.25, 0.3, 0.4, 0.15, 0.62, 0.15, 0.72, 0.32, 0.25, 0.85, 0.75, 0.85 } },
    five = { { 0.7, 0.15, 0.3, 0.15, 0.28, 0.45, 0.55, 0.42, 0.72, 0.6, 0.65, 0.82, 0.4, 0.88, 0.25, 0.8 } },
    zigzag = { { 0.15, 0.3, 0.85, 0.38, 0.15, 0.46, 0.85, 0.54, 0.15, 0.62, 0.85, 0.7 } },
}

local function write(i, shape)
    for _, s in ipairs(SHAPES[shape]) do
        stroke(i, s)
        advance(0.2)
    end
end

local pcall_ok, err = pcall(function()
    local g = page.game
    local empty = {}
    for i = 10, 81 do
        if g.given[i] == 0 then table.insert(empty, i) end
    end
    local A, B, C, D, E, F, H, T = empty[1], empty[5], empty[10], empty[14], empty[19], empty[24], empty[28], empty[32]
    check("pen is the default and the pad is gone", page.input_mode == "pen" and page.layout.pad_y == nil, page.input_mode)

    write(A, "seven"); advance(0.5)
    check("7 written", g.entry[A] == 7, g.entry[A])
    write(B, "four"); advance(0.5)
    check("4 from two strokes", g.entry[B] == 4, g.entry[B])
    write(C, "one"); advance(0.5)
    check("1 spilling into the cell above lands in its own cell", g.entry[C] == 1 and g.entry[C - 9] == 0, g.entry[C])
    -- No pause: the next stroke starting in another cell ends the 3.
    write(D, "three")
    check("digit not read before the pause", g.entry[D] == 0, g.entry[D])
    write(E, "two")
    check("next cell ends the digit", g.entry[D] == 3, g.entry[D])
    advance(0.5)
    check("2 after the pause", g.entry[E] == 2, g.entry[E])
    write(A, "zigzag"); advance(0.5)
    check("zigzag erases", g.entry[A] == 0, g.entry[A])

    page.notes_mode = true
    write(F, "five"); advance(0.5)
    check("notes mode writes a note", g.entry[F] == 0 and Logic.hasNote(g, F, 5), g.notes[F])
    page.notes_mode = false

    -- A tap still selects; a touch that jitters a few pixels is a tap too.
    page:paintTo(bb, 0, 0)
    page:onTap(nil, { pos = pt(T, 0.5, 0.5) })
    check("tap selects", page.selected == T and g.entry[T] == 0, page.selected)
    page:paintTo(bb, 0, 0)
    page:onTouch(nil, { pos = pt(B, 0.5, 0.5) })
    page:onPan(nil, { pos = pt(B, 0.52, 0.51), start_pos = pt(B, 0.5, 0.5) })
    page:onPanRelease(nil, { pos = pt(B, 0.52, 0.51) })
    advance(0.5)
    check("jittered tap selects", page.selected == B and g.entry[B] == 4, page.selected)

    -- Correcting a read: hold opens the other readings, a pick replaces the digit and is learnt.
    write(H, "seven"); advance(0.5)
    page:paintTo(bb, 0, 0)
    page:onHold(nil, { pos = pt(H, 0.5, 0.5) })
    check("hold on a written cell opens its readings", page.fix == H, page.fix)
    page:paintTo(bb, 0, 0)
    page:correct(H, 1)
    check("pick replaces the digit", g.entry[H] == 1, g.entry[H])
    check("pick is learnt", #(G_reader_settings:readSetting("paper_ink_samples") or {}) == 1, "samples")
end)
restore()
bb:free()
UIManager:close(page)
for _, k in ipairs(KEYS) do
    if saved[k] == nil then G_reader_settings:delSetting(k) else G_reader_settings:saveSetting(k, saved[k]) end
end
if not pcall_ok then return "error: " .. tostring(err) end
return (ok and "PASS" or "FAIL") .. "\n" .. table.concat(out, "\n")
