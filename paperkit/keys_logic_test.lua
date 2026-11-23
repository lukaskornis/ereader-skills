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
for _, layer in ipairs{ "letters", "symbols" } do
    local k = Keys.new()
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

if fails == 0 then print("keys logic: all PASS") else print(fails .. " FAIL") os.exit(1) end
