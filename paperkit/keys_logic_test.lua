-- Mac-side checks for the paper keyboard's editing state: `luajit paperkit/keys_logic_test.lua`.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "paperkit.koplugin/?.lua;" .. package.path
local Keys = require("paper.keys")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end
local function key(ch) return { kind = "char", ch = ch } end

-- Every row spans the full width with no overlap, so hit areas tile the keyboard.
for _, layer in ipairs{ "letters", "symbols", "lines" } do
    local k = Keys.new(nil, nil, layer == "lines")
    if layer == "symbols" then k:switchLayer() end
    for r, row in ipairs(k:rows()) do
        local edge = row[1].at
        for _, kk in ipairs(row) do
            check(math.abs(kk.at - edge) < 1e-9, layer .. " row " .. r .. " keys touch")
            edge = kk.at + kk.w
        end
        check(math.abs(row[1].at + edge - Keys.ROW_UNITS) < 1e-9, layer .. " row " .. r .. " centred in the width")
    end
end

-- Shift once capitalises one letter; lock keeps capitals; a layer switch drops shift.
local k = Keys.new()
k:tapShift(); k:press(key("a")); k:press(key("b"))
check(k:text() == "Ab", "shift once: " .. k:text())
k:lockShift(); k:press(key("c")); k:press(key("d"))
check(k:text() == "AbCD", "shift lock: " .. k:text())
k:switchLayer(); check(k.shift == "off", "layer switch drops shift")
k:press(key("1")); k:switchLayer(); k:press(key("e"))
check(k:text() == "AbCD1e", "symbols then letters: " .. k:text())

-- Editing at the cursor, multibyte characters as one.
k = Keys.new("héllo wörld")
check(k.cursor == 11, "cursor starts at the end")
k:moveTo(5); k:insert(","); check(k:text() == "héllo, wörld", "insert mid: " .. k:text())
k:moveTo(2); k:backspace(); check(k:text() == "hllo, wörld" and k.cursor == 1, "backspace multibyte: " .. k:text())
k:moveTo(99); check(k.cursor == 11, "moveTo clamps")
k:press({ kind = "space" }); k:deleteWord()
check(k:text() == "hllo, " and k.cursor == 6, "delete word takes spaces then the word: [" .. k:text() .. "]")
k:moveTo(0); k:backspace(); check(k:text() == "hllo, ", "backspace at start does nothing")
check(k:press({ kind = "enter" }) == "enter", "enter asks to submit")

-- Wrapping: one width unit per character, so lines are easy to read off.
local function chs(s) local k = Keys.new(s) return k.chars end
local function shown(s, w)
    local c = chs(s)
    local out = {}
    for _, l in ipairs(Keys.wrap(c, function(str) return #str end, w)) do
        out[#out + 1] = table.concat(c, "", l[1], l[2])
    end
    return table.concat(out, "|")
end
check(shown("the cat sat on", 7) == "the cat |sat on", "wrap at a space: " .. shown("the cat sat on", 7))
check(shown("ab\n\ncd", 9) == "ab||cd", "newlines make lines, an empty one too: " .. shown("ab\n\ncd", 9))
check(shown("abcdefghij", 4) == "abcd|efgh|ij", "long word split by characters: " .. shown("abcdefghij", 4))
check(shown("", 4) == "", "empty text is one empty line")

-- Every character lands on exactly one line in order (newlines dropped), and no line is wider than w unless it is
-- one character or ends in the hanging wrap space. Seeded random texts.
math.randomseed(7)
local alphabet = { "a", "b", "é", " ", " ", "\n" }
for _ = 1, 300 do
    local t = {}
    for _ = 1, math.random(0, 40) do t[#t + 1] = alphabet[math.random(#alphabet)] end
    local c, w = t, math.random(1, 9)
    local lines = Keys.wrap(c, function(str) return #Keys.new(str).chars end, w)
    local next_i = 1
    for _, l in ipairs(lines) do
        local gap_ok = l[1] == next_i or (l[1] == next_i + 1 and c[next_i] == "\n")
        check(gap_ok, "lines follow each other, only a newline skipped")
        local body = table.concat(c, "", l[1], l[2]):gsub(" +$", "")
        check(#Keys.new(body).chars <= w or l[2] == l[1], "line fits: [" .. body .. "] w " .. w)
        next_i = l[2] + 1
    end
    check(next_i == #c + 1, "all characters placed")
end

-- Cursor lines after edits: a cursor at a wrap shows at the next line's start; after a newline, on the new line.
local m = Keys.new("the cat sat", nil, true)
local function line() return Keys.lineOf(Keys.wrap(m.chars, function(str) return #str end, 7), m.cursor) end
check(line() == 2, "end of wrapped text is on line 2")
m:moveTo(8); check(line() == 2, "cursor at the wrap point shows on the next line")
m:moveTo(7); check(line() == 1, "cursor before the wrap space stays on line 1")
m:moveTo(3); m:press({ kind = "newline" })
check(m:text() == "the\n cat sat" and m.cursor == 4 and line() == 2, "newline moves the cursor to the next line")
m:backspace(); check(m:text() == "the cat sat" and m.cursor == 3 and line() == 1, "backspace joins the lines")
m:moveTo(11); m:press({ kind = "newline" }); m:deleteWord()
check(m:text() == "the cat ", "held backspace takes the newline then the word: [" .. m:text() .. "]")

-- A tap at the far right of a wrapped line puts the cursor before its wrap space, not on the next line.
local lines = Keys.wrap(chs("the cat sat"), function(str) return #str end, 7)
check(Keys.nearest(lines, 1, 99, function(pos) return pos end) == 7, "tap past a wrapped line's end")
check(Keys.nearest(lines, 2, 99, function(pos) return pos - 8 end) == 11, "tap past the last line's end")

-- Scrolling shows the cursor's line, moving as little as possible.
check(Keys.scroll(1, 5, 3, 8) == 3, "scroll down to the cursor")
check(Keys.scroll(4, 2, 3, 8) == 2, "scroll up to the cursor")
check(Keys.scroll(6, 4, 3, 4) == 2, "shrunk text pulls the view back")

-- Swiped words: spaced, replaceable by a pick, taken back whole, and punctuation pulls in the auto space.
local w = Keys.new("say")
w:swipe({ "hello", "jello" })
check(w:text() == "say hello ", "swipe spaces the word: [" .. w:text() .. "]")
w:pick(2)
check(w:text() == "say jello " and w.swiped.pick == 2, "pick replaces it: [" .. w:text() .. "]")
w:press(key(".")) w:press({ kind = "space" })
check(w:text() == "say jello. " and not w.swiped, "punctuation takes the space's place: [" .. w:text() .. "]")
w:tapShift(); w:swipe({ "there" }); w:press({ kind = "back" })
check(w:text() == "say jello. " and w.shift == "off", "backspace takes the swiped word whole: [" .. w:text() .. "]")
w:swipe({ "you" }); w:press({ kind = "space" }); w:press(key("a"))
check(w:text() == "say jello. you a", "space after a swipe adds none: [" .. w:text() .. "]")
w:lockShift(); w:swipe({ "ok" })
check(w:text() == "say jello. you a OK ", "shift lock swipes capitals: [" .. w:text() .. "]")
check(w:press({ kind = "enter" }) == "enter" and w:text() == "say jello. you a OK", "enter drops the auto space")

if fails == 0 then print("keys logic: all PASS") else print(fails .. " FAIL") os.exit(1) end
