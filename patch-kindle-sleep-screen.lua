-- Special Offers Kindles: KOReader draws its own sleep screen (the Sleep screen plugin) instead of the stock ad.
-- Stock KOReader leaves sleep to the framework while its ad_screensaver blanket module is loaded, so
-- Screensaver:show never runs. Unloading the module lasts until the framework restarts.
local Device = require("device")
if not Device.isSpecialOffers then return end

local logger = require("logger")
local ok, lipc = pcall(require, "liblipclua")
if not ok then
    logger.warn("kindle-sleep-screen: liblipclua missing:", lipc)
    return
end
local handle = lipc.init("com.github.koreader.sleepscreen")
if not handle then
    logger.warn("kindle-sleep-screen: no lipc handle")
    return
end
handle:set_string_property("com.lab126.blanket", "unload", "ad_screensaver")
handle:close()
Device.isSpecialOffers = false
logger.info("kindle-sleep-screen: ad_screensaver unloaded, KOReader draws the sleep screen")
