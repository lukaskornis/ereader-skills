-- Raw touch on the paper keyboard, on the emulator in real time: `./emu test paperkit`.
-- Unlike swipe_emu_test, nothing calls the keyboard's handlers: touch.lua feeds finger frames to KOReader's input
-- backend, and GestureDetector makes the touch, pans, swipe, hold and releases. Answers when the last gesture is done.
package.path = EMU_HERE .. "/paperkit/paperkit.koplugin/?.lua;" .. package.path
local UIManager = require("ui/uimanager")
local Keyboard = require("paper.keyboard")
local Swipe = require("paper.swipe")
local Touch = dofile(EMU_HERE .. "/touch.lua")

local KEY = "paper_swipe_words"
local saved = G_reader_settings:readSetting(KEY)
G_reader_settings:delSetting(KEY)
Swipe.personal({})
Swipe.lexicon()

local kb = Keyboard.ask{ title = "Touch", learn = true, onSubmit = function() end }
UIManager:forceRePaint()

local out, ok = {}, true
local function check(name, cond, got)
    table.insert(out, (cond and "ok   " or "FAIL ") .. name .. " (" .. tostring(got) .. ")")
    ok = ok and cond
end

local function letter(ch)
    for _, c in ipairs(kb.key_grid.cells) do
        if c.key.ch == ch then return { x = c.r.x + math.floor(c.r.w / 2), y = c.r.y + math.floor(c.r.h / 2) } end
    end
end
local function state()
    local s = kb.keys.swiped
    return kb.keys:text() .. " | " .. (s and table.concat(s.words, ",") or "-")
end

-- A finger through each letter's centre at about 1.7 px/ms, a frame every 15 ms.
local function wordPath(word)
    local pts, t = {}, 0
    local p = letter(word:sub(1, 1))
    table.insert(pts, { p.x, p.y, 0 })
    for i = 2, #word do
        local c = letter(word:sub(i, i))
        local n = math.max(1, math.floor(math.sqrt((c.x - p.x) ^ 2 + (c.y - p.y) ^ 2) / 25))
        for s = 1, n do
            t = t + 15
            table.insert(pts, { p.x + (c.x - p.x) * s / n, p.y + (c.y - p.y) * s / n, t })
        end
        p = c
    end
    return pts
end

local function finish(err)
    if not kb.closed then UIManager:close(kb) end
    if saved == nil then G_reader_settings:delSetting(KEY) else G_reader_settings:saveSetting(KEY, saved) end
    Swipe.personal(saved or {})
    if err then return EMU.answer("error: " .. tostring(err)) end
    EMU.answer((ok and "PASS" or "FAIL") .. "\n" .. table.concat(out, "\n"))
end

-- Each step runs in the done callback of the one before; an error anywhere still restores and answers.
local function step(fn)
    return function(...)
        local pcall_ok, err = pcall(fn, ...)
        if not pcall_ok then finish(err) end
    end
end

local w, t, o = letter("w"), letter("t"), letter("o")
return Touch.play({ wordPath("hello") }, step(function(ges)
    check("slow stroke: touch, pans, pan release", ges:match("^touch, pan x%d+, pan_release$"), ges)
    check("stroke types the word, candidates in the strip", state() == "hello  | hello,hero,help", state())
    Touch.hold(w.x, w.y, 800, step(function(ges2)
        check("hold: touch, hold, hold release", ges2 == "touch, hold, hold_release", ges2)
        check("hold types the alternate", kb.keys:text() == "hello 2", kb.keys:text())
        Touch.swipe(t.x, t.y, o.x, o.y, 250, step(function(ges3)
            check("fast drag: touch, pans, swipe", ges3:match("^touch, pan x%d+, swipe$"), ges3)
            check("swipe types a word", kb.keys:text() == "hello 2 to ", kb.keys:text())
            finish()
        end))
    end))
end))
