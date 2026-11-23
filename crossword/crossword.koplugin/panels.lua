-- Crossword overlays painted over the page: the clue list, the menu foldout and the solved card.
-- Each takes the CrosswordPage and adds its own tap targets on top of the page's.
local Kit = require("paper.kit")
local _ = require("gettext")
local Logic = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "logic.lua")

local BLACK, WHITE = Kit.BLACK, Kit.WHITE
local Panels = {}

local function clock(seconds)
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function noop() end

-- Clue list ------------------------------------------------------------------------------------------

-- Lines a clue takes in a column (at most three), so the list can be cut into pages that fit.
local function clueLines(k, text, w)
    local lines, line = 0, nil
    for word in text:gmatch("%S+") do
        if line and k:textWidth(line .. " " .. word, "subtitle") <= w then
            line = line .. " " .. word
        else
            line = word
            lines = lines + 1
        end
    end
    return math.max(1, math.min(3, lines))
end

-- Across and Down side by side, the current clue inverted, a finished answer's number struck through. Tap a
-- clue to go to it; a tap anywhere else closes the list. A list too long for the screen pages with up/down swipes.
function Panels.clues(page, bb, top)
    local k, g = page.kit, page.game
    local G = k:px(Kit.G)
    local W, H = page.dimen.w, page.dimen.h
    local x, y = G, top + G
    local w, h = W - 2 * G, H - top - 2 * G - k:px(Kit.SHADOW)
    page:target({ x = 0, y = top, w = W, h = H - top }, function() page:openList() end, noop)
    bb:paintRect(0, top, W, H - top, WHITE)
    k:raised(bb, x, y, w, h)
    local col_w = math.floor((w - 3 * G) / 2)
    local lh = k:lineHeight("subtitle") + k:px(2)
    local num_w = k:textWidth("88", "subtitle") + k:px(6)
    local text_w = col_w - num_w
    local cur = Logic.word(g)
    local head = y + G + k:px(Kit.SIZES.subtitle)
    local list_top = head + G
    local avail = y + h - G - list_top
    -- Pages of clues that fit; the list opens on the page that holds the current clue.
    local cols, open_at = {}, 1
    page.list_pages = 1
    for c, dir in ipairs({ "across", "down" }) do
        local pages, used = { {} }, 0
        for _, wd in ipairs(g.p.words) do
            if wd.dir == dir then
                local rh = clueLines(k, wd.clue or "…", text_w) * lh + k:px(6)
                if used + rh > avail and #pages[#pages] > 0 then pages[#pages + 1] = {}; used = 0 end
                table.insert(pages[#pages], { wd = wd, h = rh })
                used = used + rh
                if wd == cur then open_at = #pages end
            end
        end
        cols[c] = pages
        page.list_pages = math.max(page.list_pages, #pages)
    end
    if not page.list_offset then page.list_offset = open_at - 1 end
    for c, dir in ipairs({ "across", "down" }) do
        local pages = cols[c]
        local cx = x + G + (c - 1) * (col_w + G)
        k:text(bb, dir == "across" and _("Across") or _("Down"), "subtitle", cx, head)
        local shown = pages[math.min(#pages, page.list_offset + 1)] or {}
        local ry = list_top
        for _, e in ipairs(shown) do
            local wd = e.wd
            local base = ry + math.floor(lh * 0.8)
            k:text(bb, tostring(wd.num), "subtitle", cx + num_w - k:px(6), base, "end")
            if Logic.wordFull(g, wd) then
                local nw = k:textWidth(tostring(wd.num), "subtitle")
                bb:paintRect(cx + num_w - k:px(6) - nw - k:px(2), base - math.floor(lh * 0.3), nw + k:px(4), k.line, BLACK)
            end
            k:wrap(bb, wd.clue or "…", "subtitle", cx + num_w, base, text_w, 3)
            local r = { x = cx - k:px(4), y = ry, w = col_w + k:px(8), h = e.h }
            if wd == cur then bb:invertRect(r.x, r.y, r.w, r.h) end
            page:target(r, function()
                Logic.goWord(g, wd)
                page:openList()
            end, noop)
            ry = ry + e.h
        end
        if #pages > 1 then
            k:text(bb, (page.list_offset + 1) .. "/" .. #pages, "small", cx + col_w, head, "end")
        end
    end
end

function Panels.scroll(page, step)
    local n = page.list_pages or 1
    page.list_offset = math.max(0, math.min(n - 1, (page.list_offset or 0) + step))
    page:inputRefresh()
end

-- Menu -----------------------------------------------------------------------------------------------

-- Under the bar: the puzzle stepper (‹ title n/N ›) with the solved count, then check, reveal, reset and next.
-- A tap outside closes it.
function Panels.menu(page, bb, top)
    local k, g = page.kit, page.game
    local G = k:px(Kit.G)
    local W = page.dimen.w
    local bh = k:px(Kit.BUTTON)
    local sh = k:px(Kit.SHADOW)
    local rows = 3
    local h = 2 * G + bh + sh + 2 * G + (bh + sh + 2 * G) + rows * (bh + sh + G) - G + 2 * G
    local x, y, w = G, top + G, W - 2 * G
    page:target({ x = 0, y = 0, w = W, h = page.dimen.h }, function() page.menu_open = false end, noop)
    page:target({ x = x, y = y, w = w, h = h }, noop, noop)
    bb:paintRect(x - G, y - G, w + 2 * G, h + 2 * G, WHITE)
    k:raised(bb, x, y, w, h)
    local inner = w - 2 * G
    local sy = y + 2 * G
    -- Puzzle stepper: the arrows open the puzzle before or after; the label shows where in the list it is.
    local left = k:iconButton(bb, x + G, sy, bh, bh, "chevron-left")
    local right = k:iconButton(bb, x + G + inner - bh, sy, bh, bh, "chevron-right")
    page:target(left, function() page:stepPuzzle(-1) end)
    page:target(right, function() page:stepPuzzle(1) end)
    local solved = G_reader_settings:readSetting("crossword_solved") or {}
    local count = 0
    for _ in pairs(solved) do count = count + 1 end
    local mid = x + math.floor(w / 2)
    local base = sy + math.floor(bh / 2 + k:px(Kit.SIZES.subtitle * 0.35))
    local label = page.index .. "/" .. #page.catalog .. "  " .. g.p.title
    local lw = inner - 2 * bh - 2 * G - k:px(48)
    local tw = k:text(bb, k:fit(label, "subtitle", lw), "subtitle", mid, base, "middle")
    if solved[g.p.id] then
        local s = k:px(20)
        k:icon(bb, "check", mid + math.floor(tw / 2) + k:px(6), base - s + k:px(3), s)
    end
    sy = sy + bh + sh + 2 * G
    -- Pen (write letters on the grid) or Pad (the keys): one switch.
    local modes = { "pen", "pad" }
    local rects = k:switch(bb, x + G, sy, inner, bh, { { label = _("Pen") }, { label = _("Pad") } },
        page.input_mode == "pad" and 2 or 1)
    for n, r in ipairs(rects) do page:target(r, function() page:setInput(modes[n]) end) end
    sy = sy + bh + sh + 2 * G
    local bw = math.floor((inner - G) / 2)
    local buttons = {
        { _("Check word"), function() page:check("word") end },
        { _("Check all"), function() page:check("puzzle") end },
        { _("Reveal letter"), function() page:reveal("letter") end },
        { _("Reveal word"), function() page:reveal("word") end },
        { _("Reset"), function() page:reset() end },
        { _("Next puzzle") .. " (" .. count .. "/" .. #page.catalog .. ")", function() page:stepPuzzle(1, true) end },
    }
    for n, b in ipairs(buttons) do
        local bx = x + G + ((n - 1) % 2) * (bw + G)
        local by = sy + math.floor((n - 1) / 2) * (bh + sh + G)
        page:target(k:button(bb, bx, by, bw, bh, b[1]), b[2])
    end
end

-- Solved card ----------------------------------------------------------------------------------------

function Panels.win(page, bb, top)
    local k, g = page.kit, page.game
    local W, H = page.dimen.w, page.dimen.h
    local G = k:px(Kit.G)
    -- The finished grid stays readable but takes no input; the bar still works.
    page:target({ x = 0, y = top, w = W, h = H - top }, noop, noop)
    local bh = k:px(Kit.BUTTON)
    local pw = W - 4 * G
    local ph = 2 * G + k:px(Kit.SIZES.title) + G + k:px(Kit.SIZES.subtitle) + 2 * G + bh + k:px(Kit.SHADOW) + 2 * G
    local px = 2 * G
    -- Where the keys were (Pen: under the clue bar, over the grid's foot when there is no room).
    local top0 = math.min(page.layout.keys_top, H - ph - 2 * G)
    local py = top0 + math.floor((H - top0 - ph) / 2)
    bb:paintRect(0, top0 - G, W, H - top0 + G, WHITE)
    k:box(bb, px, py, pw, ph)
    local mid = math.floor(W / 2)
    local y = py + 2 * G + k:px(Kit.SIZES.title)
    k:text(bb, _("Solved") .. "  " .. clock(g.elapsed or 0), "title", mid, y, "middle")
    y = y + G + k:px(Kit.SIZES.subtitle)
    local sub = g.p.title
    if (g.reveals or 0) > 0 then sub = sub .. " · " .. g.reveals .. " " .. _("revealed") end
    k:text(bb, k:fit(sub, "subtitle", pw - 2 * G), "subtitle", mid, y, "middle")
    local bw = math.floor(pw / 2)
    local r = k:button(bb, mid - math.floor(bw / 2), y + 2 * G, bw, bh, _("Next puzzle"))
    page:target(r, function() page:stepPuzzle(1, true) end)
end

return Panels
