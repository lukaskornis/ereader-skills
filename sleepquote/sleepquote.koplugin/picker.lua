--[[--
Sleep picture picker: a paper Page with a grid of thumbnails, the eye first, then every picture found under Home
(and in the current picture's folder). A tap picks and closes; the current one's name is inverted. Swipes or the
footer chevrons turn pages. Frames paint at once; the page's missing thumbnails decode on the next tick and land
in one repaint, and decoded thumbnails stay cached while the page is open.
--]]--

local UIManager = require("ui/uimanager")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local Kit = require("paper.kit")
local Page = require("paper.page")

local COLS = 4
local MAX_DEPTH = 4
local MAX_PICTURES = 500

local Picker = Page:extend{
    icon = "moon",
    title = "Sleep picture",
    default_file = nil, -- the eye
    current = nil,      -- the chosen file, nil for the eye
    roots = nil,        -- folders to look in: { { path, recursive } }
    is_image = nil,     -- function(path) -> bool
    on_pick = nil,      -- function(path or nil for the eye)
}

local function scan(dir, depth, is_image, out, seen)
    if #out >= MAX_PICTURES or seen[dir] then return end
    seen[dir] = true
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return end
    local files, dirs = {}, {}
    for name in iter, obj do
        if name:sub(1, 1) ~= "." and not name:match("%.sdr$") then
            local path = dir .. "/" .. name
            local mode = lfs.attributes(path, "mode")
            if mode == "file" and is_image(path) then files[#files + 1] = path
            elseif mode == "directory" and depth > 0 then dirs[#dirs + 1] = path end
        end
    end
    table.sort(files, function(a, b) return a:lower() < b:lower() end)
    table.sort(dirs, function(a, b) return a:lower() < b:lower() end)
    for _, f in ipairs(files) do
        if #out >= MAX_PICTURES then return end
        out[#out + 1] = f
    end
    for _, d in ipairs(dirs) do scan(d, depth - 1, is_image, out, seen) end
end

function Picker:init()
    Page.init(self)
    self.page = 1
    local found, seen = {}, {}
    for _, root in ipairs(self.roots) do
        scan(root[1]:gsub("/$", ""), root[2] and MAX_DEPTH or 0, self.is_image, found, seen)
    end
    self.items = { { file = self.default_file, name = "the eye" } }
    local listed = {}
    for _, f in ipairs(found) do
        if not listed[f] then
            listed[f] = true
            self.items[#self.items + 1] = { file = f, name = f:match("[^/]+$"), custom = true }
        end
    end
    -- Open on the page that holds the current picture.
    for i, it in ipairs(self.items) do
        if it.custom and it.file == self.current then self.focus = i end
    end
    self.onSwipe = function(_, _, ges)
        if ges.direction == "west" then self:turn(1)
        elseif ges.direction == "east" then self:turn(-1) end
        return true
    end
end

-- Cells: COLS across with G gaps; a frame shaped near the screen (the sleep screen is portrait) for the thumbnail,
-- stretched so whole rows fill the body, and a small name line under it.
function Picker:layout()
    local k = self.kit
    local G, W, H = k:px(Kit.G), self.dimen.w, self.dimen.h
    local top, footer = k:px(Kit.TOPBAR) + G, k:px(Kit.BUTTON)
    local w = math.floor((W - (COLS + 1) * G) / COLS)
    local name_h = k:lineHeight("small") + math.floor(G / 2)
    local room = H - top - footer - G
    local rows = math.max(1, math.floor(room / (w * H / W + name_h + G) + 0.5))
    local th = math.max(w, math.floor(room / rows) - name_h - G)
    rows = math.max(1, math.floor(room / (th + name_h + G)))
    return { G = G, top = top, w = w, th = th, cell_h = th + name_h, rows = rows, per = rows * COLS,
        footer_y = H - footer }
end

function Picker:pages(per) return math.max(1, math.ceil(#self.items / per)) end

function Picker:turn(d)
    local per = self:layout().per
    local p = math.max(1, math.min(self:pages(per), self.page + d))
    if p == self.page then return end
    self.page = p
    self:inputRefresh()
end

function Picker:paintBody(bb)
    local k = self.kit
    local L = self:layout()
    local G, w = L.G, L.w
    if self.focus then
        self.page = math.ceil(self.focus / L.per)
        self.focus = nil
    end
    self.page = math.min(self.page, self:pages(L.per))
    local first = (self.page - 1) * L.per
    local missing = false
    for i = first + 1, math.min(#self.items, first + L.per) do
        local it = self.items[i]
        local slot = i - first - 1
        local x = G + (slot % COLS) * (w + G)
        local y = L.top + math.floor(slot / COLS) * (L.cell_h + G)
        local th = L.th
        k:box(bb, x, y, w, th)
        local iw, ih = w - 4 * k.line, th - 4 * k.line
        if it.broken then
            k:text(bb, "?", "title", x + math.floor(w / 2), y + math.floor(th / 2 + k:px(Kit.SIZES.title * 0.35)), "middle")
        elseif k:hasImage(it.file, iw, ih) then
            k:image(bb, it.file, x + 2 * k.line, y + 2 * k.line, iw, ih)
        else
            missing = true
        end
        local chosen = (it.custom and it.file == self.current) or (not it.custom and not self.current)
        local nh = L.cell_h - th
        local base = y + th + math.floor(G / 2) + k:px(Kit.SIZES.small)
        if chosen then bb:paintRect(x, y + th, w, nh, Kit.BLACK) end
        k:text(bb, k:fit(it.name, "small", w - G), "small", x + math.floor(w / 2), base, "middle",
            chosen and Kit.WHITE or nil)
        self:target({ x = x, y = y, w = w, h = L.cell_h }, function() self:pick(it) end)
    end
    bb:paintRect(0, L.footer_y, self.dimen.w, k.line, Kit.BLACK)
    local count = self:pages(L.per)
    if count > 1 then
        local prev, nxt = k:pager(bb, 0, L.footer_y, self.dimen.w, k:px(Kit.BUTTON), self.page .. " / " .. count,
            self.page <= 1, self.page >= count)
        if prev then self:target(prev, function() self:turn(-1) end) end
        if nxt then self:target(nxt, function() self:turn(1) end) end
    end
    if missing then self:decodeLater(first, L) end
end

-- Decodes this page's missing thumbnails after the frames are on screen, then repaints once.
function Picker:decodeLater(first, L)
    if self.decode_due then return end
    local page = self.page
    self.decode_due = function()
        self.decode_due = nil
        if self.closed or self.page ~= page then return end
        local iw, ih = L.w - 4 * self.kit.line, L.th - 4 * self.kit.line
        for i = first + 1, math.min(#self.items, first + L.per) do
            local it = self.items[i]
            if not it.broken then
                local ok, err = pcall(self.kit.loadImage, self.kit, it.file, iw, ih)
                if not ok then
                    it.broken = true
                    logger.warn("sleepquote: can't show", it.file, err)
                end
            end
        end
        self:refresh()
    end
    UIManager:nextTick(self.decode_due)
end

function Picker:pick(it)
    self:close()
    self.on_pick(it.custom and it.file or nil)
end

function Picker:onCloseWidget()
    if self.decode_due then UIManager:unschedule(self.decode_due); self.decode_due = nil end
    Page.onCloseWidget(self)
    self.kit:freeImages()
end

return Picker
