-- Keys: the paper keyboard's layouts and its editing state, with no KOReader requires (tested on the Mac by
-- paperkit/keys_logic_test.lua). Text is kept as UTF-8 characters with a cursor between them (0 = before the first).
local Keys = {}
Keys.__index = Keys

-- A row is a list of keys; a string is one key per character, a table is one special key with its width in
-- letter keys. Every row is 10 letter keys wide; a shorter row is centred.
local SHIFT, BACK = { kind = "shift", w = 1.5 }, { kind = "back", w = 1.5 }
local LAYER, SPACE, ENTER = { kind = "layer", w = 2 }, { kind = "space", w = 6 }, { kind = "enter", w = 2 }
local LAYOUTS = {
    letters = { { "1234567890" }, { "qwertyuiop" }, { "asdfghjkl" }, { SHIFT, "zxcvbnm", BACK }, { LAYER, SPACE, ENTER } },
    symbols = { { "1234567890" }, { "@#&*()-_=+" }, { "!?:;'\"/.," }, { "%$<>[]{}", { kind = "back", w = 2 } },
        { LAYER, SPACE, ENTER } },
    -- Capitals and backspace only, for puzzles (Crossword).
    puzzle = { { "QWERTYUIOP" }, { "ASDFGHJKL" }, { "ZXCVBNM", { kind = "back", w = 2 } } },
}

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
                    row[#row + 1] = { kind = "char", ch = ch, w = 1, at = at }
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

function Keys.new(text, layer)
    local self = setmetatable({}, Keys)
    self.chars = chars(text)
    self.cursor = #self.chars
    self.layer = layer or "letters"
    self.shift = "off" -- off, once (next letter only) or lock
    return self
end

function Keys:rows() return ROWS[self.layer] end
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

-- The word before the cursor and the spaces after it, like a held backspace on a phone.
function Keys:deleteWord()
    while self.cursor > 0 and self.chars[self.cursor] == " " do self:backspace() end
    while self.cursor > 0 and self.chars[self.cursor] ~= " " do self:backspace() end
end

function Keys:clear()
    self.chars, self.cursor = {}, 0
end

function Keys:moveTo(i)
    self.cursor = math.max(0, math.min(#self.chars, i))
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
    if kind == "char" then self:type(key.ch)
    elseif kind == "space" then self:insert(" ")
    elseif kind == "back" then self:backspace()
    elseif kind == "shift" then self:tapShift()
    elseif kind == "layer" then self:switchLayer()
    elseif kind == "enter" then return "enter" end
end

-- A long press: a letter types once in capitals, backspace takes a word, shift locks.
function Keys:hold(key)
    local kind = key.kind
    if kind == "char" then self:insert(key.ch:upper())
    elseif kind == "back" then self:deleteWord()
    elseif kind == "shift" then self:lockShift()
    else return self:press(key) end
end

return Keys
