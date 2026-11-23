--[[--
Claude chats: the Shelf's Claude tile. A paper-kit Page: a New chat button, then every chat newest first (title left,
date right), a page at a time. Left and right swipes turn pages, up and down along a side edge run the reader's own
gestures (`edge_slide`), a hold on a chat opens its action menu under it (Rename, Delete; Delete asks in the same panel). The bar's settings icon opens the settings page.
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
    for i = first + 1, math.min(#self.chats, first + per) do
        local chat = self.chats[i]
        local y = list_top + (i - first - 1) * rh
        local base = y + math.floor(rh / 2 + sbase * 0.35)
        local right = W - G
        right = right - k:text(bb, self.short_date(chat.mtime), "small", right, base, "end")
        k:text(bb, k:fit(chat.title, "subtitle", right - 2 * G), "subtitle", G, base)
        bb:paintRect(G, y + rh - k.line, W - 2 * G, k.line, Kit.BLACK)
        self:target({ x = 0, y = y, w = W, h = rh }, function() self.on_open(chat.path) end,
            function() self.held, self.held_y, self.confirm = chat, y + rh, false end)
    end
    if pages > 1 then
        k:text(bb, self.page .. " / " .. pages, "normal", math.floor(W / 2), self.dimen.h - G, "middle")
    end
    if self.held then self:paintHeld(bb) end
end

-- The held chat's actions, right under its row (above it near the bottom). Delete turns the same panel into the
-- question, so nothing else moves.
function Chats:paintHeld(bb)
    local chat = self.held
    local G = self.kit:px(Kit.G)
    local y = self.held_y + G
    if y + self:actionsHeight() > self.dimen.h - G then y = self.held_y - self:rowH() - G - self:actionsHeight() end
    local close = function() self.held = nil end
    if self.confirm then
        self:paintActions(bb, y, _("Delete this chat?"), {
            { _("Keep"), close },
            { _("Delete"), function() close(); self.on_delete(chat) end },
        }, close)
        return
    end
    self:paintActions(bb, y, chat.title, {
        { _("Rename"), function() close(); self.on_rename(chat) end },
        { _("Delete"), function() self.confirm = true end },
    }, close)
end

return Chats
