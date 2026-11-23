--[[--
Claude chat view: a paper-kit Page holding one question and its reply at a time, text only. The kit's top bar (back,
chat title, book icon for the chat as a book, indicators, settings at the far right) stays up; a small grey footer
shows context used, the exchange and page, and the 5-hour limit. Page turns run through a reply and on into the next
or previous one. While Claude writes, the new reply grows in place without ever moving the page being read; Kit.Input's
pixel diff refreshes only what changed on it.
Loaded with dofile and called with main.lua's shared helpers (`lib`), it returns the Page class.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HtmlBoxWidget = require("ui/widget/htmlboxwidget")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local _ = require("gettext")
local T = ffiutil.template
local Kit = require("paper.kit")
local Page = require("paper.page")
local Toast = require("paper.toast")
local Screen = Device.screen

return function(lib)

-- A half-written reply: drop a code fence Claude may open with, a tag cut off mid-name, web images (the relay
-- embeds them at the end) and a diagram still being drawn.
local function partialHtml(html)
    html = html:gsub("^%s*```%w*%s*", "")
    html = html:gsub("<[^>]*$", "")
    html = html:gsub("<img[^>]-https?://[^>]*>", "")
    local last_svg
    for pos in html:gmatch("()<svg") do last_svg = pos end
    if last_svg and not html:find("</svg>", last_svg, true) then
        html = html:sub(1, last_svg - 1)
    end
    return html
end

-- MuPDF's default page margin is about an inch. It squeezes a figure into whatever room is left on its page, so
-- figures move whole to the next page instead.
local VIEW_CSS = [[
@page { margin: 0; }
body { margin: 0; }
div.figure { page-break-inside: avoid; }
h2 { font-size: 1em; font-style: italic; font-weight: normal; margin: 0 0 1em; padding-bottom: 0.5em;
     border-bottom: 1px solid #888; }
h3 { font-variant: small-caps; }
p { margin: 0 0 0.7em; text-align: justify; }
p.thinking { font-style: italic; }
blockquote { margin: 0.6em 1.5em; font-style: italic; }
]] .. lib.content_css .. [[
div.follow { margin-top: 1.4em; padding-top: 0.3em; border-top: 1px solid #888; }
table.follow { width: 100%; margin: 0; }
div.follow { page-break-inside: avoid; }
table.follow td { border: none; padding: 0.3em 0; width: 50%; }
tr.last td { border-top: 1px solid #888; padding-top: 0.6em; }
table.follow a { color: black; text-decoration: none; }
a.ask { font-weight: bold; }
]]

-- Under the latest reply: steering in two columns, then Ask and New chat.
local FOLLOW_ROWS = { { "deeper", "shorter" }, { "example", "counter" }, { "simpler" } }

local function followHtml()
    local text = {}
    for _, s in ipairs(lib.steer) do text[s.id] = s.text end
    local function cell(id, class, label)
        if not id then return "<td></td>" end
        return '<td><a href="claude:' .. id .. '"' .. (class and ' class="' .. class .. '"' or "") .. ">→ "
            .. lib.escape(label or text[id]) .. "</a></td>"
    end
    local rows = {}
    for _, row in ipairs(FOLLOW_ROWS) do
        table.insert(rows, "<tr>" .. cell(row[1]) .. cell(row[2]) .. "</tr>")
    end
    table.insert(rows, '<tr class="last">' .. cell("ask", "ask", _("Ask…")) .. cell("new", nil, _("New chat")) .. "</tr>")
    return '<div class="follow"><table class="follow">' .. table.concat(rows) .. "</table></div>"
end

local ChatView = Page:extend{
    is_claudechat_view = true,
    actions = { "book-open" },
    menu = "settings",
    chat = nil,
    on_steer = nil, -- function(id)
    on_book = nil, -- function(exchange)
    on_close = nil,
    on_settings = nil,
    on_select = nil, -- function(action, text): "more" or "new"
}

function ChatView:init()
    self.title = self.chat.title
    Page.init(self)
    self:layout()
    self.box = self:newBox("")
    local body = function() return self.body end
    self.ges_events.Spread = { GestureRange:new{ ges = "spread", range = body } }
    self.ges_events.Pinch = { GestureRange:new{ ges = "pinch", range = body } }
    self.key_events = {
        TurnForward = { { Device.input.group.PgFwd } },
        TurnBack = { { Device.input.group.PgBack } },
    }
    -- The body takes swipes and selection holds itself; the bar, its cards and the footer go through Kit.Input.
    -- The box repaints its own highlight (dialog = self).
    self.onSwipe = function(_, _, ges) return self:swipe(ges) end
    self.onHold = function(_, arg, ges)
        if not self:inBody(ges.pos) then return Kit.Input.onHold(self, arg, ges) end
        self.box:onHoldStartText(nil, ges)
        return true
    end
    self.onHoldPan = function(_, arg, ges)
        if not self.box.hold_start_pos then return Kit.Input.onHoldPan(self, arg, ges) end
        self.box:onHoldPanText(nil, ges)
        return true
    end
    self.onHoldRelease = function(_, arg, ges)
        if not self.box.hold_start_pos then return Kit.Input.onHoldRelease(self, arg, ges) end
        self.box:onHoldReleaseText(function(text) self:onSelected(text) end, ges)
        return true
    end
    self.index = self:exchangeCount()
end

-- Text size, spacing and margin from the settings, and the body they leave under the bar and over the footer.
function ChatView:layout()
    local cfg, k = lib.config(), self.kit
    self.margin = Screen:scaleBySize(lib.text_setting(cfg, "margin"))
    self.font_size = Screen:scaleBySize(lib.text_setting(cfg, "text_size"))
    self.css = VIEW_CSS .. string.format("body { line-height: %.2f; }", lib.text_setting(cfg, "line_spacing"))
    local G = k:px(Kit.G)
    self.footer_h = k:lineHeight("small") + G
    local top = k:px(Kit.TOPBAR) + self.margin
    self.body = Geom:new{ x = self.margin, y = top, w = self.dimen.w - 2 * self.margin,
        h = self.dimen.h - top - self.footer_h - G }
end

function ChatView:inBody(pos)
    return not self.card and pos.y >= self.body.y and pos.y < self.body.y + self.body.h
end

function ChatView:newBox(html)
    local box = HtmlBoxWidget:new{
        dimen = Geom:new{ x = self.body.x, y = self.body.y, w = self.body.w, h = self.body.h },
        dialog = self,
        highlight_text_selection = true,
    }
    box:setContent(html, self.css, self.font_size)
    return box
end

function ChatView:onAction() if not self.pending then self.on_book(self.index) end end
function ChatView:onMenu() self.on_settings() end
function ChatView:onBack() self.on_close() end

function ChatView:paintBody(bb, top)
    local k = self.kit
    self.box:paintTo(bb, self.body.x, self.body.y)
    -- Taps on the text: a claude: link steers, else the left half turns back and the right half on.
    self:target({ x = 0, y = top, w = self.dimen.w, h = self.dimen.h - top }, function(x, y)
        local id = not self.pending and self:linkAt({ x = x, y = y })
        if id then
            self.on_steer(id)
            return
        end
        self:turn(x < self.dimen.w / 2 and -1 or 1)
    end)
    self:paintFooter(bb)
end

-- Context used on the left, the exchange and the page in the middle, the 5-hour limit on the right; small grey.
function ChatView:paintFooter(bb)
    local k, cfg = self.kit, lib.config()
    local usage = self.chat.usage or {}
    local box = self.box
    local left, center, right = "", "", ""
    if lib.shown(cfg, "show_context") and usage.context and usage.window and usage.window > 0 then
        left = T(_("context %1%"), math.floor(100 * usage.context / usage.window + 0.5))
    end
    local parts = {}
    if self:lastIndex() > 1 then parts[#parts + 1] = T(_("%1 of %2"), self.index, self:lastIndex()) end
    if self.pending and self.index == self:lastIndex() then
        parts[#parts + 1] = _("writing…")
    elseif lib.shown(cfg, "show_pages") and box.page_count > 1 then
        parts[#parts + 1] = box.page_number .. " / " .. box.page_count
    end
    center = table.concat(parts, "  ·  ")
    if lib.shown(cfg, "show_five_hour") and usage.five_hour then
        right = T(_("5h %1%"), math.floor(100 * usage.five_hour + 0.5))
    end
    local x = math.max(k:px(Kit.G), self.margin)
    local base = self.dimen.h - k:px(Kit.G)
    local grey = Blitbuffer.COLOR_DARK_GRAY
    k:text(bb, left, "small", x, base, nil, grey)
    k:text(bb, center, "small", math.floor(self.dimen.w / 2), base, "middle", grey)
    k:text(bb, right, "small", self.dimen.w - x, base, "end", grey)
end

function ChatView:exchangeCount()
    return math.floor(#self.chat.turns / 2)
end

function ChatView:lastIndex()
    return self:exchangeCount() + (self.pending and 1 or 0)
end

-- MuPDF sizes an svg by its width and height attributes alone, so a viewBox-only diagram comes out tiny: give it
-- the full text width in pixels and the height its viewBox implies, kept within one page.
function ChatView:fitSvg(tag)
    local _, _, vb_w, vb_h = tag:match("viewBox%s*=%s*\\?[\"']%s*([%d.-]+)[%s,]+([%d.-]+)[%s,]+([%d.]+)[%s,]+([%d.]+)")
    for _, attr in ipairs({ "width", "height" }) do
        tag = tag:gsub("%s" .. attr .. "%s*=%s*\\?([\"'])[^\"']*\\?%1", "")
    end
    vb_w, vb_h = tonumber(vb_w), tonumber(vb_h)
    if not vb_w or vb_w <= 0 or not vb_h or vb_h <= 0 then return tag end
    local width = self.body.w
    local height = width * vb_h / vb_w
    local max_height = 0.8 * self.body.h
    if height > max_height then
        width, height = width * max_height / height, max_height
    end
    return (tag:gsub("^<svg", string.format('<svg width="%d" height="%d"', width, height)))
end

-- Question i with its reply; the one being written (past the saved ones) shows the text so far.
function ChatView:exchangeHtml(i)
    local question, reply
    if i <= self:exchangeCount() then
        local user = self.chat.turns[2 * i - 1]
        question, reply = user.label or user.text, self.chat.turns[2 * i].html
    else
        question = self.pending.question
        reply = self.pending.html ~= "" and partialHtml(self.pending.html)
            or '<p class="thinking">' .. _("Thinking") .. string.rep(".", self.pending.dots) .. "</p>"
    end
    reply = reply:gsub("<svg[^>]*>", function(tag) return self:fitSvg(tag) end)
        :gsub("<svg.-</svg>", '<div class="figure">%0</div>')
        :gsub("<img[^>]*>", '<div class="figure">%0</div>')
    local follow = (i == self:exchangeCount() and not self.pending) and followHtml() or ""
    return "<h2>" .. lib.escape(question) .. "</h2>" .. reply .. follow
end

-- Lays exchange i out in a new box at page (clamped) and frees the old one.
function ChatView:replaceBox(i, page)
    local old = self.box
    local box = self:newBox(self:exchangeHtml(i))
    box:setPageNumber(math.max(1, math.min(page, box.page_count)))
    self.box = box
    old:free()
end

-- Shows exchange i at its first page, or at its last when paging back into it. Repaints happen through the
-- caller's Kit.Input refresh (a tap) or here (a key, a reply).
function ChatView:show(i, at_end)
    self.index = i
    self:replaceBox(i, at_end and math.huge or 1)
end

-- A reply can land while a card (send failed, selection) covers the view: then the whole view is marked dirty, so
-- what shows when the card closes is current, not only the strip under it.
function ChatView:refresh()
    local stack = UIManager._window_stack
    if not self.closed and stack[#stack] and stack[#stack].widget ~= self then
        UIManager:setDirty(self, "ui")
        return
    end
    Page.refresh(self)
end

-- Re-renders the exchange in view keeping the reader on their page; the pixel diff repaints only what changed.
function ChatView:rerender()
    self:replaceBox(self.index, self.box.page_number)
    self:refresh()
end

function ChatView:turn(direction)
    local box = self.box
    local page = box.page_number + direction
    if page >= 1 and page <= box.page_count then
        box:setPageNumber(page)
        box:freeBb()
        return
    end
    local next_index = self.index + direction
    if next_index >= 1 and next_index <= self:lastIndex() then
        self:show(next_index, direction < 0)
    end
end

-- Up or down along a side edge runs the reader's own edge gestures; any other swipe on the text turns.
function ChatView:swipe(ges)
    if lib.edge_slide(self, ges) then return true end
    if not self:inBody(ges.pos) then return Kit.Input.onSwipe(self, nil, ges) end
    local forward = { west = 1, north = 1, east = -1, south = -1 }
    if not forward[ges.direction] then return true end
    self:turn(forward[ges.direction])
    self:refresh()
    return true
end

-- claude: links on the page steer the chat; checked here rather than through HtmlBoxWidget's link callback,
-- which stays silent when "tap to follow links" is off.
function ChatView:linkAt(pos)
    local box = self.box
    local at = box:getPosFromAbsPos(pos)
    local link = at and box:getLinkByPosition(at)
    return link and tostring(link.uri or ""):match("^claude:(%a+)")
end

function ChatView:onTurnForward() self:turn(1); self:refresh(); return true end
function ChatView:onTurnBack() self:turn(-1); self:refresh(); return true end

-- A new question goes out: it gets its own exchange, shown at once with "Thinking" until text arrives.
function ChatView:beginPending(question)
    self.pending = { question = question, html = "", dots = 1 }
    self:show(self:lastIndex())
    self:refresh()
end

function ChatView:updatePending(html, dots)
    if html ~= "" then dots = self.pending.dots end
    if html == self.pending.html and dots == self.pending.dots then return end
    self.pending.html, self.pending.dots = html, dots
    if self.index == self:lastIndex() then self:rerender() end
end

-- The reply was saved into the chat (or failed): the exchange stays in view either way, as saved text or gone.
function ChatView:endPending()
    local was_live = self.index == self:lastIndex()
    self.pending = nil
    if self:exchangeCount() == 0 then return end
    if was_live and self.index <= self:exchangeCount() then
        self:rerender()
        return
    end
    self:show(math.min(self.index, self:exchangeCount()))
    self:refresh()
end

-- Copy, More on that (in this chat) or New chat for the selected text, on a kit card; the highlight goes with it.
-- While a reply is being written only Copy is offered: a second question would cut it off.
function ChatView:onSelected(text)
    local box = self.box
    local row = { { _("Copy"), function() Device.input.setClipboardText(text) end } }
    if not self.pending then
        table.insert(row, { _("More on that"), function() self.on_select("more", text) end })
        table.insert(row, { _("New chat"), function() self.on_select("new", text) end })
    end
    -- The card closes (and unselects) before the action runs.
    Toast.show(lib.shorten(text, 60), { buttons = row, onClose = function()
        if box:clearHighlight() then box:redrawHighlight() end
    end })
end

-- The settings changed: lay the exchange in view out again from its first page.
function ChatView:applySettings()
    self:layout()
    if self:lastIndex() > 0 then
        self:replaceBox(self.index, 1)
    else
        self.box:free()
        self.box = self:newBox("")
    end
    UIManager:setDirty(self, "full")
end

-- Spread and pinch change the text size by two points, saved like the Settings stepper.
function ChatView:zoom(direction)
    local cfg = lib.config()
    local size = lib.text_setting(cfg, "text_size") + 2 * direction
    cfg.text_size = math.max(lib.text_size_min, math.min(lib.text_size_max, size))
    lib.save_config(cfg)
    self:applySettings()
    return true
end

function ChatView:onSpread() return self:zoom(1) end
function ChatView:onPinch() return self:zoom(-1) end

function ChatView:onCloseWidget()
    self.box:free()
    Page.onCloseWidget(self)
end

return ChatView
end
