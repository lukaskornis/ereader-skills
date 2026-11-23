-- Keys: the paper keyboard's layouts and its editing state, with no KOReader requires (tested on the Mac by
-- paperkit/keys_logic_test.lua). Text is kept as UTF-8 characters with a cursor between them (0 = before the first).
local Keys = {}
Keys.__index = Keys

-- A row is a list of keys; a string is one key per character, a table is one special key with its width in
-- letter keys. Every row is 10 letter keys wide; a shorter row is centred.
local SHIFT, BACK = { kind = "shift", w = 1.5 }, { kind = "back", w = 1.5 }
local LAYER, SPACE, ENTER = { kind = "layer", w = 2 }, { kind = "space", w = 6 }, { kind = "enter", w = 2 }
-- Multi-line fields trade some space bar for a newline key.
local LINE_ROW = { LAYER, { kind = "space", w = 4 }, { kind = "newline", w = 2 }, ENTER }
local LAYOUTS = {
    letters = { { "qwertyuiop" }, { "asdfghjkl" }, { SHIFT, "zxcvbnm", BACK }, { LAYER, SPACE, ENTER } },
    symbols = { { "1234567890" }, { "@#&*()-_=+" }, { "!?:;'\"/.," }, { "%$<>[]{}", { kind = "back", w = 2 } },
        { LAYER, SPACE, ENTER } },
    -- Capitals and backspace only, for puzzles (Crossword); no alternates.
    puzzle = { { "QWERTYUIOP" }, { "ASDFGHJKL" }, { "ZXCVBNM", { kind = "back", w = 2 } } },
}
for _, name in ipairs{ "letters", "symbols" } do
    local rows = { unpack(LAYOUTS[name]) }
    rows[#rows] = LINE_ROW
    LAYOUTS[name .. "_lines"] = rows
end

-- A long press on a letter types its alternate (shown small in the key's corner): digits on the top row, the
-- symbols searches and questions use most below, so the symbols layer is rarely needed.
local ALTS = {}
do
    local letters, alts = "qwertyuiopasdfghjklzxcvbnm", "1234567890@#&*-+=()?!'\",./"
    for i = 1, #letters do ALTS[letters:sub(i, i)] = alts:sub(i, i) end
end

local function chars(s)
    local out = {}
    for ch in (s or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end

-- Rows of { kind, ch, w, at }: at is the key's left edge in letter keys from the row's start (shorter rows centred).
local ROWS = {}
for name, layout in pairs(LAYOUTS) do
    local rows = {}
    for _, spec in ipairs(layout) do
        local row, at = {}, 0
        for _, part in ipairs(spec) do
            if type(part) == "string" then
                for _, ch in ipairs(chars(part)) do
                    local alt = name:match("^letters") and ALTS[ch] or nil
                    row[#row + 1] = { kind = "char", ch = ch, alt = alt, w = 1, at = at }
                    at = at + 1
                end
            else
                row[#row + 1] = { kind = part.kind, w = part.w, at = at }
                at = at + part.w
            end
        end
        for _, key in ipairs(row) do key.at = key.at + (10 - at) / 2 end
        rows[#rows + 1] = row
    end
    ROWS[name] = rows
end
Keys.ROW_UNITS = 10

-- multiline: the field takes newlines (a newline key on the bottom row).
function Keys.new(text, layer, multiline)
    local self = setmetatable({}, Keys)
    self.multiline = multiline or false
    self.chars = chars(text)
    self.cursor = #self.chars
    self.layer = layer or "letters"
    self.shift = "off" -- off, once (next letter only) or lock
    return self
end

function Keys:rows() return ROWS[self.multiline and self.layer .. "_lines" or self.layer] or ROWS[self.layer] end
function Keys:text() return table.concat(self.chars) end
function Keys:slice(i, j) return table.concat(self.chars, "", i, j) end

-- What a character key shows and types: letters follow shift, everything else is as is.
function Keys:label(ch)
    if self.shift ~= "off" and self.layer == "letters" then return ch:upper() end
    return ch
end

function Keys:insert(s)
    for _, ch in ipairs(chars(s)) do
        table.insert(self.chars, self.cursor + 1, ch)
        self.cursor = self.cursor + 1
    end
end

function Keys:type(ch)
    self:insert(self:label(ch))
    if self.shift == "once" then self.shift = "off" end
end

function Keys:backspace()
    if self.cursor == 0 then return end
    table.remove(self.chars, self.cursor)
    self.cursor = self.cursor - 1
end

local BLANK = { [" "] = true, ["\n"] = true }

-- The word before the cursor and the spaces after it, like a held backspace on a phone.
function Keys:deleteWord()
    while self.cursor > 0 and BLANK[self.chars[self.cursor]] do self:backspace() end
    while self.cursor > 0 and not BLANK[self.chars[self.cursor]] do self:backspace() end
end

function Keys:clear()
    self.chars, self.cursor, self.swiped = {}, 0, nil
end

function Keys:moveTo(i)
    self.cursor = math.max(0, math.min(#self.chars, i))
    self.swiped = nil
end

-- Swipe typing. The last swiped word stays open (self.swiped: from, n, words, pick, case) until the next edit:
-- a candidate pick replaces it, backspace takes it back whole, punctuation pulls in its trailing space.
local PUNCT = { ["."] = true, [","] = true, ["?"] = true, ["!"] = true, [":"] = true, [";"] = true }

-- A word as shift had it when swiped: once = capital first letter, lock = all capitals.
function Keys.cased(word, case)
    if case == "lock" then return word:upper() end
    if case == "once" then return word:sub(1, 1):upper() .. word:sub(2) end
    return word
end

local function put(self, s)
    local word = Keys.cased(s.words[s.pick], s.case)
    self.cursor = s.from
    self:insert(word .. " ")
    s.n = #chars(word) + 1
end

-- Types the best of words (candidates, best first) with a space after it, and one before unless the cursor
-- follows a blank or starts the text.
function Keys:swipe(words)
    if not words or #words == 0 then return end
    local case = self.layer == "letters" and self.shift or "off"
    if self.shift == "once" then self.shift = "off" end
    if self.cursor > 0 and not BLANK[self.chars[self.cursor]] then self:insert(" ") end
    local s = { from = self.cursor, words = words, pick = 1, case = case }
    put(self, s)
    self.swiped = s
end

-- Replaces the last swiped word with candidate i.
function Keys:pick(i)
    local s = self.swiped
    if not s or not s.words[i] then return end
    self.cursor = s.from + s.n
    for _ = 1, s.n do self:backspace() end
    s.pick = i
    put(self, s)
end

function Keys:tapShift()
    self.shift = self.shift == "off" and "once" or "off"
end

function Keys:lockShift() self.shift = "lock" end

function Keys:switchLayer()
    self.layer = self.layer == "letters" and "symbols" or "letters"
    self.shift = "off"
end

-- A tap on key; returns "enter" when it asks to submit.
function Keys:press(key)
    local kind = key.kind
    local s = self.swiped
    if s and kind ~= "shift" and kind ~= "layer" then
        self.swiped = nil
        -- Right after a swipe: backspace takes the word and its space, space and enter don't add a second
        -- space, punctuation goes where the space was.
        if kind == "back" then
            for _ = 1, s.n do self:backspace() end
            return
        end
        if kind == "space" then return end
        if kind == "enter" or kind == "newline" or (kind == "char" and PUNCT[key.ch]) then self:backspace() end
    end
    if kind == "char" then self:type(key.ch)
    elseif kind == "space" then self:insert(" ")
    elseif kind == "newline" then self:insert("\n")
    elseif kind == "back" then self:backspace()
    elseif kind == "shift" then self:tapShift()
    elseif kind == "layer" then self:switchLayer()
    elseif kind == "enter" then return "enter" end
end

-- A long press: a letter types its alternate (or itself in capitals without one), backspace takes a word, shift locks.
function Keys:hold(key)
    local kind = key.kind
    if kind ~= "shift" then self.swiped = nil end
    if kind == "char" then self:insert(key.alt or key.ch:upper())
    elseif kind == "back" then self:deleteWord()
    elseif kind == "shift" then self:lockShift()
    else return self:press(key) end
end

-- Wrapping for a multi-line field. measure(str) gives a string's width; w is the line width. Returns lines as
-- { i, j }: chars i..j sit on the line (j = i - 1 when empty). A newline ends a line and belongs to neither; a
-- space where a line wraps stays at the end of the earlier line; a word wider than a line is split by characters.
function Keys.wrap(chars, measure, w)
    local lines, n = {}, #chars
    local start, x, p = 1, 0, 1
    while p <= n do
        local ch = chars[p]
        if ch == "\n" then
            lines[#lines + 1] = { start, p - 1 }
            start, x, p = p + 1, 0, p + 1
        elseif ch == " " then
            x, p = x + measure(" "), p + 1
        else
            local q = p
            while q < n and not BLANK[chars[q + 1]] do q = q + 1 end
            local ww = measure(table.concat(chars, "", p, q))
            if x + ww <= w then
                x, p = x + ww, q + 1
            elseif x > 0 then
                lines[#lines + 1] = { start, p - 1 }
                start, x = p, 0
            else
                -- A word wider than the line: as many characters as fit (at least one), the rest goes on.
                local lo, hi = p, q
                while lo < hi do
                    local mid = math.ceil((lo + hi) / 2)
                    if measure(table.concat(chars, "", p, mid)) <= w then lo = mid else hi = mid - 1 end
                end
                lines[#lines + 1] = { start, lo }
                start, x, p = lo + 1, 0, lo + 1
            end
        end
    end
    lines[#lines + 1] = { start, n }
    return lines
end

-- The line the cursor shows on: a cursor where a line wraps goes to the start of the next one.
function Keys.lineOf(lines, cursor)
    for l = #lines, 1, -1 do
        if lines[l][1] - 1 <= cursor then return l end
    end
    return 1
end

-- The cursor positions on line l: from its start to its end, minus the wrap point that belongs to the next line.
function Keys.lineSpan(lines, l)
    local i, j = lines[l][1], lines[l][2]
    local nxt = lines[l + 1]
    if nxt and nxt[1] == j + 1 and j >= i then j = j - 1 end
    return i - 1, j
end

-- The cursor position on line l nearest to x, where at(pos) is the x of a cursor at pos on that line.
function Keys.nearest(lines, l, x, at)
    local lo, hi = Keys.lineSpan(lines, l)
    local best, dist = lo, math.huge
    for pos = lo, hi do
        local d = math.abs(at(pos) - x)
        if d < dist then best, dist = pos, d end
    end
    return best
end

-- The first visible line of a field `rows` lines tall over `count` lines, moved as little as possible from
-- `first` so that `line` (the cursor's) shows.
function Keys.scroll(first, line, rows, count)
    first = math.max(1, math.min(first or 1, count - rows + 1))
    if line < first then return line end
    if line > first + rows - 1 then return line - rows + 1 end
    return first
end

return Keys
