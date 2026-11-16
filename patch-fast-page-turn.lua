-- Page turns refresh with the "fast" waveform (DU on Kobo Mk6 and Kindle) instead of "partial" (AUTO).
-- The full_refresh_count flash still happens: the promotion turn is passed through as "partial".
-- Fast swipes are coalesced: a turn within TURN_WINDOW of the last refreshed one only redraws the
-- framebuffer, and one refresh at the end of the window shows the latest page. Without it the panel
-- queues every update and the last page lands ~1 s after a burst of 10 swipes.
-- Toggle: Settings > Screen > E-ink settings > Fast page turns (setting fast_page_turn, on by default).
-- Only on e-ink screens.
local Device = require("device")
if not Device:hasEinkScreen() then return end

local UIManager = require("ui/uimanager")
local time = require("ui/time")
local ReaderRolling = require("apps/reader/modules/readerrolling")
local ReaderPaging = require("apps/reader/modules/readerpaging")
local MenuSorter = require("ui/menusorter")
local _ = require("gettext")

local fast_page_turn_item = {
    text = _("Fast page turns"),
    help_text = _("Turn pages with the fast black-and-white waveform. Quicker, with a little ghosting until the next full refresh."),
    checked_func = function() return G_reader_settings:nilOrTrue("fast_page_turn") end,
    callback = function() G_reader_settings:flipNilOrTrue("fast_page_turn") end,
}

-- The menu tables are rebuilt with dofile on every menu setup, and MenuSorter consumes them,
-- so the item is added just before each sort.
local original_merge_and_sort = MenuSorter.mergeAndSort
MenuSorter.mergeAndSort = function(self, name, items, order)
    local eink = items.screen_eink_opt
    if eink and eink.sub_item_table then
        table.insert(eink.sub_item_table, fast_page_turn_item)
    end
    return original_merge_and_sort(self, name, items, order)
end

local turning_page = false

local function wrapPageTurn(module)
    local original = module.onGotoViewRel
    module.onGotoViewRel = function(...)
        turning_page = true
        local ok, result = pcall(original, ...)
        turning_page = false
        if not ok then error(result, 0) end
        return result
    end
end
wrapPageTurn(ReaderRolling)
wrapPageTurn(ReaderPaging)

local TURN_WINDOW = time.s(0.3)
local last_turn_refresh = 0
local flush_scheduled = false
local swallow_fallback = false

local function flushDeferredTurn()
    flush_scheduled = false
    last_turn_refresh = 0
    turning_page = true
    UIManager:setDirty(nil, "partial")
    turning_page = false
end

local original_repaint = UIManager._repaint
UIManager._repaint = function(self)
    original_repaint(self)
    swallow_fallback = false
end

local original_refresh = UIManager._refresh
UIManager._refresh = function(self, mode, region, dither)
    -- _repaint's own catch-all "partial" for a page whose refresh was deferred.
    if swallow_fallback and not turning_page and mode == "partial" and not region then
        swallow_fallback = false
        return
    end
    if turning_page and mode == "partial" and not region and not self.currently_scrolling then
        local now = time.now()
        if now - last_turn_refresh < TURN_WINDOW then
            swallow_fallback = true
            if not flush_scheduled then
                flush_scheduled = true
                UIManager:scheduleIn(time.to_s(TURN_WINDOW - (now - last_turn_refresh)), flushDeferredTurn)
            end
            return
        end
        last_turn_refresh = now
    end
    -- Only the reader's whole-screen repaint; regional and scrolling refreshes keep their own modes.
    if not turning_page or G_reader_settings:isFalse("fast_page_turn") or mode ~= "partial" or region or self.currently_scrolling or self.refresh_counted then
        return original_refresh(self, mode, region, dither)
    end
    local count = self.FULL_REFRESH_COUNT
    if count > 0 and (self.refresh_count + 1) % count == count - 1 then
        return original_refresh(self, mode, region, dither)
    end
    if count > 0 then
        self.refresh_count = (self.refresh_count + 1) % count
    end
    self.refresh_counted = true
    return original_refresh(self, "fast", region, dither)
end
