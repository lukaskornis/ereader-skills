--[[
Crossword rules with no KOReader dependency (tested on the Mac by crossword/logic_test.lua).
A puzzle is { id, title, author, w, h, solution = { [i] = "A" | false (block) }, words, clues }, cells numbered
row by row from 1. A game is a puzzle plus the player's entries, the cursor and its direction, reveal and check
marks, and an undo stack. Puzzles come from ipuz files (JSON, puzzazz.com/ipuz/v2).
]]
local Logic = {}

-- JSON -----------------------------------------------------------------------------------------------

-- JSON null inside arrays, so positions hold (an omitted ipuz cell is null).
Logic.NULL = setmetatable({}, { __tostring = function() return "null" end })

local function utf8(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

local ESC = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }

-- Returns the decoded value, or nil and an error.
function Logic.decodeJSON(s)
    local pos = 1
    local function fail(msg) error({ json = msg .. " at " .. pos }) end
    local function ws() pos = s:find("[^ \t\r\n]", pos) or #s + 1 end
    local value
    local function str()
        pos = pos + 1
        local out = {}
        while true do
            local a, b = s:find('["\\]', pos)
            if not a then fail("unterminated string") end
            out[#out + 1] = s:sub(pos, a - 1)
            if s:sub(a, a) == '"' then pos = a + 1 break end
            local e = s:sub(a + 1, a + 1)
            if e == "u" then
                local cp = tonumber(s:sub(a + 2, a + 5), 16) or fail("bad \\u")
                pos = a + 6
                if cp >= 0xD800 and cp <= 0xDBFF and s:sub(pos, pos + 1) == "\\u" then
                    local lo = tonumber(s:sub(pos + 2, pos + 5), 16) or 0
                    cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
                    pos = pos + 6
                end
                out[#out + 1] = utf8(cp)
            else
                out[#out + 1] = ESC[e] or fail("bad escape")
                pos = a + 2
            end
        end
        return table.concat(out)
    end
    function value()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            local t = {}
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "}" then pos = pos + 1 return t end
            while true do
                ws()
                if s:sub(pos, pos) ~= '"' then fail("key expected") end
                local k = str()
                ws()
                if s:sub(pos, pos) ~= ":" then fail("colon expected") end
                pos = pos + 1
                t[k] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "}" then return t end
                if d ~= "," then fail("comma expected") end
            end
        elseif c == "[" then
            local t, n = {}, 0
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "]" then pos = pos + 1 return t end
            while true do
                n = n + 1
                t[n] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "]" then return t end
                if d ~= "," then fail("comma expected") end
            end
        elseif c == '"' then
            return str()
        elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4 return true
        elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5 return false
        elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4 return Logic.NULL
        end
        local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
        if not num or num == "" then fail("unexpected '" .. c .. "'") end
        pos = pos + #num
        return tonumber(num) or fail("bad number")
    end
    local ok, res = pcall(function()
        local v = value()
        ws()
        if pos <= #s then fail("trailing text") end
        return v
    end)
    if ok then return res end
    if type(res) == "table" and res.json then return nil, res.json end
    return nil, tostring(res)
end

-- Grid and words -------------------------------------------------------------------------------------

-- Word starts in reading order: a cell starts an across word when the cell on its left is a block or the edge
-- and the one on its right is open; same for down. Returns numbers[i] and the words, across then down,
-- each { dir, num, cells }.
function Logic.number(w, h, open)
    local numbers, across, down, n = {}, {}, {}, 0
    local function isOpen(r, c) return r >= 1 and c >= 1 and r <= h and c <= w and open[(r - 1) * w + c] end
    for r = 1, h do
        for c = 1, w do
            if isOpen(r, c) then
                local a = not isOpen(r, c - 1) and isOpen(r, c + 1)
                local d = not isOpen(r - 1, c) and isOpen(r + 1, c)
                if a or d then
                    n = n + 1
                    numbers[(r - 1) * w + c] = n
                end
                if a then
                    local cells, cc = {}, c
                    while isOpen(r, cc) do cells[#cells + 1] = (r - 1) * w + cc; cc = cc + 1 end
                    across[#across + 1] = { dir = "across", num = n, cells = cells }
                end
                if d then
                    local cells, rr = {}, r
                    while isOpen(rr, c) do cells[#cells + 1] = (rr - 1) * w + c; rr = rr + 1 end
                    down[#down + 1] = { dir = "down", num = n, cells = cells }
                end
            end
        end
    end
    local words = {}
    for _, wd in ipairs(across) do words[#words + 1] = wd end
    for _, wd in ipairs(down) do words[#words + 1] = wd end
    return numbers, words
end

-- Clue text may hold HTML: tags go, the common entities become characters.
local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
local function plain(s)
    s = s:gsub("<[^>]*>", "")
    s = s:gsub("&(%a+);", function(e) return ENTITIES[e] end)
    s = s:gsub("&#(%d+);", function(d) return utf8(tonumber(d)) end)
    return (s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

local function cellValue(v)
    if type(v) == "table" and v ~= Logic.NULL then
        if v.value ~= nil then return v.value end
        return v.cell
    end
    return v
end

-- ipuz text to a puzzle. Returns the puzzle, or nil and why. Checksums and styles are ignored; a rebus
-- (more than one letter in a cell) is kept as is.
function Logic.parseIpuz(text, id)
    if type(text) ~= "string" then return nil, "no text" end
    -- ipuz v1 files are JSONP: ipuz({...})
    local body = text:match("^%s*ipuz%s*%((.*)%)%s*;?%s*$") or text
    local j, err = Logic.decodeJSON(body)
    if type(j) ~= "table" then return nil, err or "not an object" end
    local dim = j.dimensions
    local w, h = type(dim) == "table" and tonumber(dim.width), type(dim) == "table" and tonumber(dim.height)
    if not w or not h or w < 2 or h < 2 or w > 25 or h > 25 then return nil, "bad dimensions" end
    if type(j.solution) ~= "table" then return nil, "no solution" end
    local block = j.block or "#"
    local solution, open = {}, {}
    for r = 1, h do
        local row = j.solution[r]
        local prow = type(j.puzzle) == "table" and j.puzzle[r]
        if type(row) ~= "table" then return nil, "short solution" end
        for c = 1, w do
            local i = (r - 1) * w + c
            local v = cellValue(row[c])
            local pv = type(prow) == "table" and cellValue(prow[c])
            local blocked = v == nil or v == Logic.NULL or v == block or tostring(v) == tostring(block)
                or pv == block or pv == Logic.NULL
            if blocked then
                solution[i] = false
            else
                v = tostring(v):upper()
                if not v:find("^%S+$") then return nil, "empty solution cell " .. r .. "," .. c end
                solution[i] = v
                open[i] = true
            end
        end
    end
    local numbers, words = Logic.number(w, h, open)
    local byKey = {}
    for _, wd in ipairs(words) do byKey[wd.dir .. wd.num] = wd end
    local clues = type(j.clues) == "table" and j.clues or {}
    for key, list in pairs(clues) do
        local dir = tostring(key):lower():match("^(%a+)")
        if (dir == "across" or dir == "down") and type(list) == "table" then
            local order = 0
            for _, entry in ipairs(list) do
                local num, txt
                if type(entry) == "string" then
                    -- A bare string takes the next word of that direction in order.
                    order = order + 1
                    local k = 0
                    for _, wd in ipairs(words) do
                        if wd.dir == dir then
                            k = k + 1
                            if k == order then num = wd.num end
                        end
                    end
                    txt = entry
                elseif type(entry) == "table" and entry[1] ~= nil then
                    num, txt = entry[1], entry[2]
                elseif type(entry) == "table" then
                    num, txt = entry.number, entry.clue
                end
                if type(num) == "table" then num = num[1] end
                local wd = byKey[dir .. tostring(tonumber(num) or num)]
                if wd and type(txt) == "string" then wd.clue = plain(txt) end
            end
        end
    end
    if #words == 0 then return nil, "no words" end
    -- The file's own numbers, kept to compare with ours.
    local given = {}
    if type(j.puzzle) == "table" then
        for r = 1, h do
            local prow = j.puzzle[r]
            for c = 1, w do
                local v = type(prow) == "table" and tonumber(cellValue(prow[c]))
                if v and v > 0 then given[(r - 1) * w + c] = v end
            end
        end
    end
    local function str(v) return type(v) == "string" and plain(v) or nil end
    return {
        id = id, title = str(j.title), author = str(j.author), copyright = str(j.copyright),
        w = w, h = h, solution = solution, numbers = numbers, given_numbers = given, words = words,
    }
end

-- Game -----------------------------------------------------------------------------------------------

local function cellWords(p)
    if p.cell_words then return p.cell_words end
    local cw = {}
    for _, wd in ipairs(p.words) do
        for k, i in ipairs(wd.cells) do
            cw[i] = cw[i] or {}
            cw[i][wd.dir] = wd
            wd.pos = wd.pos or {}
            wd.pos[i] = k
        end
    end
    p.cell_words = cw
    return cw
end

function Logic.new(p)
    local g = { p = p, entry = {}, revealed = {}, wrong = {}, undo = {}, elapsed = 0, done = false, dir = "across" }
    for i = 1, p.w * p.h do g.entry[i] = "" end
    cellWords(p)
    local first = p.words[1]
    g.dir, g.cursor = first.dir, first.cells[1]
    return g
end

function Logic.isBlock(g, i) return not g.p.solution[i] end

-- The word through cell i in dir, or nil.
function Logic.wordAt(g, i, dir)
    local cw = cellWords(g.p)[i]
    return cw and cw[dir]
end

function Logic.word(g) return Logic.wordAt(g, g.cursor, g.dir) end

local function other(dir) return dir == "across" and "down" or "across" end

-- A tap on a cell: the same cell again turns the direction; another cell takes the cursor, turning only when
-- the cell has no word the current way.
function Logic.select(g, i)
    if not i or Logic.isBlock(g, i) then return false end
    if i == g.cursor then
        Logic.toggle(g)
        return true
    end
    g.cursor = i
    if not Logic.wordAt(g, i, g.dir) then g.dir = other(g.dir) end
    return true
end

function Logic.toggle(g)
    if Logic.wordAt(g, g.cursor, other(g.dir)) then g.dir = other(g.dir) end
end

local function wordFull(g, wd)
    for _, i in ipairs(wd.cells) do
        if g.entry[i] == "" then return false end
    end
    return true
end
Logic.wordFull = wordFull

local function firstEmpty(g, wd)
    for _, i in ipairs(wd.cells) do
        if g.entry[i] == "" then return i end
    end
end

-- Puts the cursor on word wd: its first empty cell, or its first cell when full.
function Logic.goWord(g, wd)
    g.dir = wd.dir
    g.cursor = firstEmpty(g, wd) or wd.cells[1]
end

-- The next (step 1) or previous (-1) clue in the list order, across then down, wrapping.
function Logic.nextClue(g, step, skip_full)
    local words, cur = g.p.words, Logic.word(g)
    local at = 1
    for k, wd in ipairs(words) do
        if wd == cur then at = k end
    end
    for n = 1, #words do
        local wd = words[(at - 1 + n * step) % #words + 1]
        if not skip_full or not wordFull(g, wd) then
            Logic.goWord(g, wd)
            return wd
        end
    end
end

-- Undo records hold { i, old entry, old revealed } per changed cell.
local function set(g, rec, i, v, revealed)
    rec[#rec + 1] = { i, g.entry[i], g.revealed[i] or false }
    g.entry[i] = v
    g.revealed[i] = revealed or nil
    g.wrong[i] = nil
end

local function commit(g, rec)
    if #rec == 0 then return {} end
    g.undo[#g.undo + 1] = rec
    local changed = {}
    for k, r in ipairs(rec) do changed[k] = r[1] end
    g.done = Logic.complete(g)
    return changed
end

-- Typing a letter: it goes in the cursor cell (a revealed letter stays), then the cursor moves on. In a word
-- that still has gaps it skips to the next empty cell, wrapping inside the word; a word typed full sends it to
-- the next clue with gaps; in a word that was already full it steps one cell and stops at the word's end.
function Logic.type(g, letter)
    if g.done then return {} end
    local i, wd = g.cursor, Logic.word(g)
    local rec = {}
    local was_full = wd and wordFull(g, wd)
    if not g.revealed[i] and g.entry[i] ~= letter then set(g, rec, i, letter) end
    local changed = commit(g, rec)
    if not wd or g.done then return changed end
    local k = wd.pos[i]
    if was_full then
        if k < #wd.cells then g.cursor = wd.cells[k + 1] end
        return changed
    end
    for n = k + 1, #wd.cells do
        if g.entry[wd.cells[n]] == "" then g.cursor = wd.cells[n] return changed end
    end
    local gap = firstEmpty(g, wd)
    if gap then g.cursor = gap return changed end
    Logic.nextClue(g, 1, true)
    return changed
end

-- Backspace clears the cursor cell when it holds a letter; otherwise it steps back one cell in the word and
-- clears that. Revealed letters stay.
-- Writing a letter straight onto cell i (Pen): it goes there, the cursor moves there and stays (the next letter
-- is written where the pen goes), the direction kept when the cell has a word that way. "" erases. A revealed
-- letter stays.
function Logic.write(g, i, letter)
    if g.done or not i or Logic.isBlock(g, i) then return {} end
    g.cursor = i
    if not Logic.wordAt(g, i, g.dir) then g.dir = other(g.dir) end
    local rec = {}
    if not g.revealed[i] and g.entry[i] ~= letter then set(g, rec, i, letter) end
    return commit(g, rec)
end

-- Clears every cell in `cells` (a zigzag over part of a word) as one undo step; revealed letters stay.
function Logic.erase(g, cells)
    if g.done then return {} end
    local rec = {}
    for _, i in ipairs(cells) do
        if not Logic.isBlock(g, i) and not g.revealed[i] and g.entry[i] ~= "" then set(g, rec, i, "") end
    end
    return commit(g, rec)
end

function Logic.backspace(g)
    if g.done then return {} end
    local i, wd = g.cursor, Logic.word(g)
    local rec = {}
    if g.entry[i] ~= "" then
        if not g.revealed[i] then set(g, rec, i, "") end
        return commit(g, rec)
    end
    if not wd or wd.pos[i] == 1 then return {} end
    i = wd.cells[wd.pos[i] - 1]
    g.cursor = i
    if g.entry[i] ~= "" and not g.revealed[i] then set(g, rec, i, "") end
    return commit(g, rec)
end

local function scopeCells(g, scope)
    if scope == "letter" then return { g.cursor } end
    if scope == "word" then return (Logic.word(g) or { cells = { g.cursor } }).cells end
    local all = {}
    for i = 1, g.p.w * g.p.h do
        if not Logic.isBlock(g, i) then all[#all + 1] = i end
    end
    return all
end

-- Marks filled cells that differ from the answer ("word" or "puzzle"); returns how many are wrong.
function Logic.check(g, scope)
    local n = 0
    for _, i in ipairs(scopeCells(g, scope)) do
        if g.entry[i] ~= "" and g.entry[i] ~= g.p.solution[i] then
            g.wrong[i] = true
            n = n + 1
        end
    end
    g.checks = (g.checks or 0) + 1
    return n
end

-- Shows the answer for the cursor cell ("letter") or its word ("word"); revealed cells keep a mark.
function Logic.reveal(g, scope)
    if g.done then return {} end
    local rec = {}
    for _, i in ipairs(scopeCells(g, scope)) do
        if g.entry[i] ~= g.p.solution[i] or not g.revealed[i] then set(g, rec, i, g.p.solution[i], true) end
    end
    if #rec > 0 then g.reveals = (g.reveals or 0) + #rec end
    return commit(g, rec)
end

-- Clears every entry and mark, one undo step.
function Logic.reset(g)
    local rec = {}
    for i = 1, g.p.w * g.p.h do
        if g.entry[i] ~= "" or g.revealed[i] then set(g, rec, i, "") end
    end
    g.wrong, g.done = {}, false
    return commit(g, rec)
end

function Logic.undo(g)
    local rec = table.remove(g.undo)
    if not rec then return {} end
    local changed = {}
    for k = #rec, 1, -1 do
        local i, v, rv = rec[k][1], rec[k][2], rec[k][3]
        g.entry[i], g.revealed[i], g.wrong[i] = v, rv or nil, nil
        changed[#changed + 1] = i
    end
    g.cursor = rec[1][1]
    if not Logic.word(g) then g.dir = other(g.dir) end
    g.done = Logic.complete(g)
    return changed
end

function Logic.complete(g)
    for i = 1, g.p.w * g.p.h do
        local s = g.p.solution[i]
        if s and g.entry[i] ~= s then return false end
    end
    return true
end

function Logic.full(g)
    for i = 1, g.p.w * g.p.h do
        if g.p.solution[i] and g.entry[i] == "" then return false end
    end
    return true
end

-- Save -----------------------------------------------------------------------------------------------

local UNDO_KEEP = 200

-- A cell as one character: "-" empty, "#" block, a capital letter, a lower-case one when revealed; a rebus
-- entry (more than one letter) is kept in brackets.
local function code(v, revealed)
    if v == false then return "#" end
    if v == "" then return "-" end
    if #v > 1 then v = "[" .. v .. "]" end
    return revealed and v:lower() or v
end

local function decode(s)
    local out, pos = {}, 1
    while pos <= #s do
        local ch = s:sub(pos, pos)
        if ch == "[" then
            local e = s:find("]", pos, true)
            if not e then return nil end
            ch = s:sub(pos, e)
            pos = e + 1
        else
            pos = pos + 1
        end
        local inner = ch:match("^%[(.*)%]$") or ch
        if ch == "-" then out[#out + 1] = { "" }
        elseif ch == "#" then out[#out + 1] = { false }
        else out[#out + 1] = { inner:upper(), inner ~= inner:upper() } end
    end
    return out
end

function Logic.serialize(g)
    local cells = {}
    for i = 1, g.p.w * g.p.h do
        if Logic.isBlock(g, i) then cells[i] = "#" else cells[i] = code(g.entry[i], g.revealed[i]) end
    end
    local undo = {}
    for k = math.max(1, #g.undo - UNDO_KEEP + 1), #g.undo do
        local parts = {}
        for _, r in ipairs(g.undo[k]) do parts[#parts + 1] = r[1] .. "." .. code(r[2], r[3]) end
        undo[#undo + 1] = table.concat(parts, ",")
    end
    return table.concat({
        "c1", tostring(g.p.w), tostring(g.p.h), table.concat(cells), tostring(g.cursor), g.dir,
        tostring(math.floor(g.elapsed or 0)), g.done and "1" or "0", tostring(g.checks or 0),
        tostring(g.reveals or 0), table.concat(undo, ";"),
    }, "|")
end

-- Restores progress on puzzle p; nil when the string isn't a save for a grid of this shape.
function Logic.deserialize(s, p)
    if type(s) ~= "string" or not p then return nil end
    local f = {}
    for part in (s .. "|"):gmatch("([^|]*)|") do f[#f + 1] = part end
    if f[1] ~= "c1" or #f ~= 11 or tonumber(f[2]) ~= p.w or tonumber(f[3]) ~= p.h then return nil end
    local cells = decode(f[4])
    if not cells or #cells ~= p.w * p.h then return nil end
    local g = Logic.new(p)
    for i, c in ipairs(cells) do
        if (c[1] == false) ~= Logic.isBlock(g, i) then return nil end
        if c[1] then g.entry[i], g.revealed[i] = c[1], c[2] or nil end
    end
    local cur = tonumber(f[5])
    if cur and not Logic.isBlock(g, cur) and cur <= p.w * p.h then g.cursor = cur end
    g.dir = f[6] == "down" and "down" or "across"
    if not Logic.word(g) then g.dir = other(g.dir) end
    g.elapsed, g.done = tonumber(f[7]) or 0, f[8] == "1"
    g.checks, g.reveals = tonumber(f[9]) or 0, tonumber(f[10]) or 0
    for rec in f[11]:gmatch("[^;]+") do
        local r = {}
        for i, v in rec:gmatch("(%d+)%.([^,]+)") do
            local c = decode(v)
            if not c or not c[1] or c[1][1] == false then return nil end
            r[#r + 1] = { tonumber(i), c[1][1], c[1][2] or false }
        end
        if #r > 0 then g.undo[#g.undo + 1] = r end
    end
    return g
end

-- The grid as text, for tests: rows joined by "/", "#" block, "." empty, the cursor cell in brackets,
-- then the direction.
function Logic.snapshot(g)
    local rows = {}
    for r = 1, g.p.h do
        local row = {}
        for c = 1, g.p.w do
            local i = (r - 1) * g.p.w + c
            local ch = Logic.isBlock(g, i) and "#" or (g.entry[i] ~= "" and g.entry[i] or ".")
            if g.wrong[i] then ch = ch:lower() end
            row[c] = i == g.cursor and "[" .. ch .. "]" or ch
        end
        rows[r] = table.concat(row)
    end
    return table.concat(rows, "/") .. " " .. g.dir
end

return Logic
