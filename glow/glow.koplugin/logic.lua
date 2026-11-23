-- Glow logic: no KOReader requires, tested on the Mac with `luajit glow/logic_test.lua`.
-- A light is { b = brightness 0..100, t = ramp position 0..1 }. The ramp is a list of evenly
-- spaced stops, each a mix of the three LED strings { r, g, w } as fractions of full.
local Logic = {}

-- Seen by eye on the Aura One (2026-11-23): green is much stronger than red, so equal red and
-- green looks citrus green; warm colours need little of it.
Logic.DEFAULT_STOPS = {
    { r = 0, g = 0, w = 1 },       -- white
    { r = 1, g = 0.45, w = 0.15 }, -- yellow
    { r = 1, g = 0.2, w = 0 },     -- orange, about 2000 K
    { r = 1, g = 0, w = 0 },       -- red
}
Logic.STOP_NAMES = { "White", "Yellow", "Orange", "Red" }

-- Scenes are anchors on the room-light axis (raw visible counts, ~256 is no light at all).
-- Between anchors the light blends on a log scale, so it follows the room smoothly.
Logic.SCENE_ORDER = { "dark", "lamp", "sun" }
Logic.DEFAULT_SCENES = {
    dark = { vis = 300, b = 4, t = 1 },
    lamp = { vis = 1900, b = 25, t = 2 / 3 },
    sun = { vis = 8000, b = 0, t = 0 },
}
-- Taught anchors stay at least this ratio apart, so the order dark < lamp < sun always holds.
Logic.SCENE_GAP = 1.5

-- Perceived brightness grows much slower than LED current; squaring keeps the low end usable.
Logic.GAMMA = 2
-- How far the colour slides toward the red end as the light dims, when Redder-when-dim is on.
Logic.REDDER_STRENGTH = 0.6

-- Smaller changes are skipped, so the light doesn't twitch between two close readings.
Logic.MIN_STEP_B = 3
Logic.MIN_STEP_T = 0.04

local function clamp(x, lo, hi)
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end

-- This form lands exactly on b at k = 1, so a finished fade equals its target.
local function lerp(a, b, k) return a * (1 - k) + b * k end

function Logic.defaults()
    local stops, scenes = {}, {}
    for i, s in ipairs(Logic.DEFAULT_STOPS) do stops[i] = { r = s.r, g = s.g, w = s.w } end
    for name, s in pairs(Logic.DEFAULT_SCENES) do scenes[name] = { vis = s.vis, b = s.b, t = s.t } end
    return { stops = stops, scenes = scenes, redder = true }
end

-- The { r, g, w } mix at ramp position t.
function Logic.mix(stops, t)
    t = clamp(t, 0, 1)
    local n = #stops
    if n == 1 then return stops[1].r, stops[1].g, stops[1].w end
    local x = t * (n - 1)
    local i = math.min(math.floor(x) + 1, n - 1)
    local k = x - (i - 1)
    local a, c = stops[i], stops[i + 1]
    return lerp(a.r, c.r, k), lerp(a.g, c.g, k), lerp(a.w, c.w, k)
end

-- Ramp position after Redder-when-dim: full brightness keeps t, darkness pulls toward 1.
function Logic.effectiveT(cfg, b, t)
    if not cfg.redder then return t end
    local dim = 1 - clamp(b, 0, 100) / 100
    return t + (1 - t) * Logic.REDDER_STRENGTH * dim * dim
end

-- Channel values 0..255 for the three strings.
function Logic.channels(cfg, b, t)
    if b <= 0 then return 0, 0, 0 end
    local level = (clamp(b, 0, 100) / 100) ^ Logic.GAMMA
    local mr, mg, mw = Logic.mix(cfg.stops, Logic.effectiveT(cfg, b, t))
    local r = math.floor(mr * 255 * level + 0.5)
    local g = math.floor(mg * 255 * level + 0.5)
    local w = math.floor(mw * 255 * level + 0.5)
    if r + g + w > 0 then return r, g, w end
    -- Rounded to nothing at the faint end: keep the strongest string on at its lowest step.
    if mr >= mg and mr >= mw then return 1, 0, 0 end
    if mg >= mw then return 0, 1, 0 end
    return 0, 0, 1
end

-- The light the room asks for at this visible reading.
function Logic.target(cfg, vis)
    local x = math.log(math.max(vis, 1))
    local order = Logic.SCENE_ORDER
    local first, last = cfg.scenes[order[1]], cfg.scenes[order[#order]]
    if x <= math.log(first.vis) then return first.b, first.t end
    if x >= math.log(last.vis) then return last.b, last.t end
    for i = 2, #order do
        local a, c = cfg.scenes[order[i - 1]], cfg.scenes[order[i]]
        local xc = math.log(c.vis)
        if x <= xc then
            local k = (x - math.log(a.vis)) / (xc - math.log(a.vis))
            return lerp(a.b, c.b, k), lerp(a.t, c.t, k)
        end
    end
    return last.b, last.t
end

-- The scene whose anchor is nearest this reading on the log scale.
function Logic.nearestScene(cfg, vis)
    local x = math.log(math.max(vis, 1))
    local best, best_d
    for _, name in ipairs(Logic.SCENE_ORDER) do
        local d = math.abs(x - math.log(cfg.scenes[name].vis))
        if not best_d or d < best_d then best, best_d = name, d end
    end
    return best
end

-- "This is <scene> now": moves that scene's anchor here and pushes its neighbours out of the way.
function Logic.teach(cfg, scene, vis)
    local order = Logic.SCENE_ORDER
    local at
    for i, name in ipairs(order) do
        if name == scene then at = i end
    end
    assert(at, "unknown scene " .. tostring(scene))
    cfg.scenes[scene].vis = math.max(vis, 1)
    for i = at - 1, 1, -1 do
        local s, up = cfg.scenes[order[i]], cfg.scenes[order[i + 1]]
        s.vis = math.min(s.vis, up.vis / Logic.SCENE_GAP)
    end
    for i = at + 1, #order do
        local s, down = cfg.scenes[order[i]], cfg.scenes[order[i - 1]]
        s.vis = math.max(s.vis, down.vis * Logic.SCENE_GAP)
    end
end

-- A change made by hand becomes the preset of the scene nearest the room light.
function Logic.learn(cfg, vis, b, t)
    local s = cfg.scenes[Logic.nearestScene(cfg, vis)]
    s.b, s.t = b, t
end

-- The light to fade to, or nil to leave it.
function Logic.decide(cur_b, cur_t, b, t)
    if b == cur_b and t == cur_t then return nil end
    if b == 0 then
        if cur_b == 0 then return nil end
        return 0, t
    end
    if cur_b == 0 or math.abs(b - cur_b) >= Logic.MIN_STEP_B or math.abs(t - cur_t) >= Logic.MIN_STEP_T then
        return b, t
    end
    return nil
end

-- Fade position k in 0..1 → light, eased so the start and end are gentle.
function Logic.fade(b0, t0, b1, t1, k)
    k = clamp(k, 0, 1)
    k = k * k * (3 - 2 * k)
    return lerp(b0, b1, k), lerp(t0, t1, k)
end

-- psals_data: "vis ir ps1 ps2 ps3".
function Logic.parseSensor(line)
    if not line then return nil end
    local vis, ir = line:match("^(%d+)%s+(%d+)")
    if not vis then return nil end
    return tonumber(vis), tonumber(ir)
end

-- Median of three reads: one stray sample can't move the light.
function Logic.median3(a, b, c)
    if a > b then a, b = b, a end
    if b > c then b = c end
    return a > b and a or b
end

return Logic
