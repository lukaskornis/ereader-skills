-- Golden tape for swipe typing on the paper keyboard, on the emulator: `./emu test paperkit`.
-- Swipes (key centre to key centre, with points in between like pan events) go through the keyboard's own gesture
-- handlers; the tape is the text and candidates each step must leave.
package.path = EMU_HERE .. "/paperkit/paperkit.koplugin/?.lua;" .. package.path
local UIManager = require("ui/uimanager")
local Keyboard = require("paper.keyboard")
local Swipe = require("paper.swipe")

local KEY = "paper_swipe_words"
local saved = G_reader_settings:readSetting(KEY)
G_reader_settings:delSetting(KEY)
Swipe.personal({})

local submitted
local kb = Keyboard.ask{ title = "Swipe", learn = true, onSubmit = function(text) submitted = text end }
local bb = require("ffi/blitbuffer").new(kb.dimen.w, kb.dimen.h)
local function paint() kb:paintTo(bb, 0, 0) end

local out, ok = {}, true
local function check(name, cond, got)
    table.insert(out, (cond and "ok   " or "FAIL ") .. name .. " (" .. tostring(got) .. ")")
    ok = ok and cond
end

local function centre(r) return { x = r.x + math.floor(r.w / 2), y = r.y + math.floor(r.h / 2) } end
local function keyAt(match)
    for _, c in ipairs(kb.key_grid.cells) do
        if match(c.key) then return centre(c.r) end
    end
end
local function letter(ch) return keyAt(function(k) return k.ch == ch end) end
local function kind(name) return keyAt(function(k) return k.kind == name end) end

-- Touch on the first letter, pans every ~20 px through each next key's centre, release on the last.
local function swipe(word)
    paint()
    local start = letter(word:sub(1, 1))
    kb:onTouch(nil, { pos = start })
    local px, py = start.x, start.y
    for i = 2, #word do
        local c = letter(word:sub(i, i))
        local steps = math.max(1, math.floor(math.sqrt((c.x - px) ^ 2 + (c.y - py) ^ 2) / 20))
        for s = 1, steps do
            kb:onPan(nil, { pos = { x = math.floor(px + (c.x - px) * s / steps), y = math.floor(py + (c.y - py) * s / steps) },
                start_pos = start })
        end
        px, py = c.x, c.y
    end
    kb:onPanRelease(nil, { pos = { x = px, y = py } })
end
local function tap(pos) paint(); kb:onTap(nil, { pos = pos }) end
local function state()
    local s = kb.keys.swiped
    return kb.keys:text() .. " | " .. (s and table.concat(s.words, ",") or "-")
end

local pcall_ok, err = pcall(function()
    Swipe.lexicon()
    swipe("hello")
    check("swipe types the best word, candidates in the strip", state() == "hello  | hello,hero,help", state())
    -- The strip's cells sit on the keys: tap the second.
    local grid = kb.key_grid
    local strip_h = kb.kit:px(36)
    tap({ x = grid.x + math.floor((kb.dimen.w - 2 * grid.x) / 2), y = grid.y - math.floor(strip_h / 2) })
    check("strip tap swaps the word", state() == "hero  | hello,hero,help", state())
    tap(kind("back"))
    check("backspace after a swipe takes the word", state() == " | -", state())
    tap(letter("a"))
    swipe("world")
    check("swipe after typed text spaces itself", state() == "a world  | world,worked,wield", state())
    -- A finger that wobbles inside one key types it, a still hold its alternate.
    paint()
    local q = letter("q")
    kb:onTouch(nil, { pos = q })
    kb:onPan(nil, { pos = { x = q.x + 15, y = q.y + 10 }, start_pos = q })
    kb:onPanRelease(nil, { pos = { x = q.x + 15, y = q.y + 10 } })
    paint()
    kb:onHold(nil, { pos = letter("w") })
    check("wobble taps, hold types the alternate", kb.keys:text() == "a world q2", kb.keys:text())
    tap(kind("enter"))
    check("submit", submitted == "a world q2", submitted)
    check("submitted words learnt, not tokens with digits", Swipe.personal().world == 1 and not Swipe.personal().q2
        and not Swipe.personal().q, Swipe.personal().world)
end)
bb:free()
if not kb.closed then UIManager:close(kb) end
if saved == nil then G_reader_settings:delSetting(KEY) else G_reader_settings:saveSetting(KEY, saved) end
Swipe.personal(saved or {})
if not pcall_ok then return "error: " .. tostring(err) end
return (ok and "PASS" or "FAIL") .. "\n" .. table.concat(out, "\n")
