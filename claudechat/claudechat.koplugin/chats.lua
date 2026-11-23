--[[--
Claude chats: the Shelf's Claude tile. A paper-kit Page: a New chat button, then every chat newest first (title left,
date right), a page at a time. Left and right swipes turn pages, up and down along a side edge run the reader's own
gestures (`edge_slide`), a hold on a chat shows pencil and trash buttons inline at the right of its row (trash asks in the same row). The bar's settings icon opens the settings page.
--]]--

local UIManager = require("ui/uimanager")
local _ = require("gettext")
local Kit = require("paper.kit")
local Page = require("paper.page")

local Chats = Page:extend{
    is_claudechat_chats = true,
    icon = "claude",
    title = "Claude",
    menu = "settings",
    list = nil,        -- function() -> { { path, title, mtime } } newest first
    short_date = nil,  -- function(mtime) -> string
    edge_slide = nil,  -- function(window, ges) -> true when it ran a gesture
    on_new = nil,
    on_open = nil,     -- function(path)
    on_rename = nil,   -- function(chat)
    on_delete = nil,   -- function(chat)
    on_settings = nil,
    on_close = nil,
}

function Chats:init()
    Page.init(self)
    self.page = 1
    self.chats = self.list()
    self.onSwipe = function(_, _, ges)
        if self.edge_slide(self, ges) then return true end
        if ges.direction == "west" then self:turn(1) elseif ges.direction == "east" then self:turn(-1) end
        return true
    end
end

function Chats:onBack() self.on_close() end
function Chats:onMenu() self.on_settings() end

-- Reads the chats folder again: after a reply or a new chat the list changes order.
function Chats:reload()
    self.chats = self.list()
    UIManager:setDirty(self, "ui")
end

function Chats:rowH() return self.kit:px(Kit.BUTTON + Kit.G) end

function Chats:perPage()
    local k = self.kit
    local used = k:px(Kit.TOPBAR) + k:px(Kit.G) + k:px(Kit.BUTTON + Kit.SHADOW + Kit.G) + k:px(Kit.BUTTON)
    return math.max(1, math.floor((self.dimen.h - used) / self:rowH()))
end

function Chats:turn(step)
    self.held = nil
    local pages = math.max(1, math.ceil(#self.chats / self:perPage()))
    local page = math.max(1, math.min(pages, self.page + step))
    if page == self.page then return end
    self.page = page
    self:refresh()
end

function Chats:paintBody(bb, top)
    local k = self.kit
    local G, bh, W, rh = k:px(Kit.G), k:px(Kit.BUTTON), self.dimen.w, self:rowH()
    local r = k:button(bb, G, top + G, W - 2 * G, bh, "New chat")
    self:target(r, function() self.on_new() end)
    local list_top = top + G + bh + k:px(Kit.SHADOW) + G
    local per = self:perPage()
    local pages = math.max(1, math.ceil(#self.chats / per))
    self.page = math.min(self.page, pages)
    local first = (self.page - 1) * per
    local sbase = k:px(Kit.SIZES.subtitle)
    local held_row
    for i = first + 1, math.min(#self.chats, first + per) do
        local chat = self.chats[i]
        local y = list_top + (i - first - 1) * rh
        local base = y + math.floor(rh / 2 + sbase * 0.35)
        local right = W - G
        if chat == self.held then
            held_row = { chat = chat, y = y, base = base }
        else
            right = right - k:text(bb, self.short_date(chat.mtime), "small", right, base, "end")
            k:text(bb, k:fit(chat.title, "subtitle", right - 2 * G), "subtitle", G, base)
        end
        bb:paintRect(G, y + rh - k.line, W - 2 * G, k.line, Kit.BLACK)
        self:target({ x = 0, y = y, w = W, h = rh }, function() self.on_open(chat.path) end,
            function() self.held, self.confirm = chat, false end)
    end
    if pages > 1 then
        k:text(bb, self.page .. " / " .. pages, "normal", math.floor(W / 2), self.dimen.h - G, "middle")
    end
    if held_row then self:paintHeld(bb, held_row) else self.held = nil end
end

-- A held chat shows its actions inline at the right of its own row (pencil, trash); trash asks in the same row
-- (Delete, or x to keep). The title gives way, nothing else moves, so only that row redraws. A tap elsewhere
-- puts the row back.
function Chats:paintHeld(bb, row)
    local k = self.kit
    local G, W, rh = k:px(Kit.G), self.dimen.w, self:rowH()
    local chat = self.held
    local side = k:px(Kit.TOUCH)
    local by = row.y + math.floor((rh - k.line - side) / 2)
    local close = function() self.held, self.confirm = nil, false end
    self:target({ x = 0, y = 0, w = W, h = self.dimen.h }, close, close)
    local noop = function() end
    self:target({ x = 0, y = row.y, w = W, h = rh }, noop, noop)
    local x = W - G - side
    local title_right
    if self.confirm then
        self:target(k:iconButton(bb, x, by, side, side, "x"), function() self.confirm = false end)
        local label = _("Delete")
        local dw = k:textWidth(label, "subtitle") + k:px(26) + 2 * G
        local dx = x - G - dw
        self:target(k:accent(bb, dx, by, dw, side, label, { icon = "trash" }), function() close(); self.on_delete(chat) end)
        title_right = dx - G
    else
        self:target(k:iconButton(bb, x, by, side, side, "trash"), function() self.confirm = true end)
        local px = x - G - side
        self:target(k:iconButton(bb, px, by, side, side, "pencil"), function() close(); self.on_rename(chat) end)
        title_right = px - G
    end
    k:text(bb, k:fit(chat.title, "subtitle", title_right - G), "subtitle", G, row.base)
end

return Chats
