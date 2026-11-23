-- TimePick.ask{ title, icon, minutes, onSubmit(minutes), onCancel() }: a Page for a time of day (KOReader's
-- DateTimeWidget replaced). Direct input: the 24 hours as one kit switch (6 columns), the minutes in fives as a
-- second, and the primary button "Set 07:30" with − and + either side for single minutes (hold repeats, rapid
-- taps step 5 and 10). Rows grow to fill the screen, cells at most square. Back cancels; it closes before onSubmit.
local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Page = require("paper.page")

local DAY = 24 * 60
local COLS = 6

local TimePick = Page:extend{
    minutes = 0,
    onSubmit = nil,
    onCancel = nil,
}

function TimePick.ask(opts)
    local p = TimePick:new(opts)
    UIManager:show(p, "ui")
    return p
end

function TimePick.text(minutes)
    return string.format("%02d:%02d", math.floor(minutes / 60), minutes % 60)
end

local HOURS, MINUTES = {}, {}
for h = 0, 23 do HOURS[h + 1] = { label = string.format("%02d", h) } end
for m = 0, 11 do MINUTES[m + 1] = { label = string.format(":%02d", m * 5) } end

function TimePick:init()
    self.minutes = math.floor(tonumber(self.minutes) or 0) % DAY
    Page.init(self)
end

function TimePick:onBack()
    self:close()
    if self.onCancel then self.onCancel() end
end

function TimePick:submit()
    self:close()
    if self.onSubmit then self.onSubmit(self.minutes) end
end

function TimePick:paintBody(bb, top)
    local k = self.kit
    local G, W, H = k:px(Kit.G), self.dimen.w, self.dimen.h
    local btn_h, shadow = k:px(Kit.BUTTON), k:px(Kit.SHADOW)
    -- Six switch rows (4 of hours, 2 of minutes) share what the button and gaps leave, cells at most square.
    local w = W - 2 * G
    local room = H - top - G - 2 * shadow - 2 * G - 2 * G - btn_h - shadow - G
    local rh = math.max(k:px(Kit.TOUCH), math.min(math.floor(w / COLS), math.floor(room / 6)))
    local y = top + G
    local hour, minute = math.floor(self.minutes / 60), self.minutes % 60
    for i, r in ipairs(k:switch(bb, G, y, w, rh, HOURS, hour + 1, COLS)) do
        self:target(r, function() self.minutes = (i - 1) * 60 + self.minutes % 60 end)
    end
    y = y + 4 * rh + shadow + 2 * G
    local chosen = minute % 5 == 0 and minute / 5 + 1 or nil
    for i, r in ipairs(k:switch(bb, G, y, w, rh, MINUTES, chosen, COLS)) do
        self:target(r, function() self.minutes = hour * 60 + (i - 1) * 5 end)
    end
    y = y + 2 * rh + shadow + 2 * G
    local side = btn_h
    local minus = k:accent(bb, G, y, side, side, "", { icon = "minus", square = true })
    local plus = k:accent(bb, W - G - side, y, side, side, "", { icon = "plus", square = true })
    local bw = w - 2 * (side + G)
    self:target(k:button(bb, G + side + G, y, bw, btn_h, "Set " .. TimePick.text(self.minutes)),
        function() self:submit() end)
    table.insert(self.hits, { id = "minus", r = minus, step = function(n) self.minutes = (self.minutes - n) % DAY end })
    table.insert(self.hits, { id = "plus", r = plus, step = function(n) self.minutes = (self.minutes + n) % DAY end })
end

return TimePick
