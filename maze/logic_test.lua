-- Run: luajit maze/logic_test.lua
local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local Logic = dofile(DIR .. "maze.koplugin/logic.lua")

local failures = 0
local function check(cond, msg)
    if not cond then
        failures = failures + 1
        print("FAIL: " .. msg)
    end
end

-- A finger that starts on the pen and is moved in steps of at most 0.25 cell.
local function newFinger(g)
    local f = { x = g.hx, y = g.hy }
    check(Logic.begin(g, f.x, f.y, 1, 0.5) == "head", "finger grabs the pen")
    return f
end

local function moveTo(g, f, x, y)
    local dx, dy = x - f.x, y - f.y
    local steps = math.max(1, math.ceil(math.max(math.abs(dx), math.abs(dy)) / 0.25))
    for i = 1, steps do
        Logic.follow(g, f.x + dx * i / steps, f.y + dy * i / steps)
    end
    f.x, f.y = x, y
end

local function cellCenter(g, cell)
    local cx = cell % g.cols
    return cx + 0.5, (cell - cx) / g.cols + 0.5
end

-- Every cell reachable, a tree of passages plus one loop per plaza, goal reachable. Deterministic.
for _, size in ipairs(Logic.SIZES) do
    for _, aspect in ipairs({ 1.0, 1.33, 1.5 }) do
        for seed = 1, 25 do
            local g = Logic.generate(size.key, aspect, seed)
            local path, reached = Logic.solve(g)
            local cells = g.cols * g.rows
            local passages = 0
            for _, v in ipairs(g.openH) do if v then passages = passages + 1 end end
            for _, v in ipairs(g.openV) do if v then passages = passages + 1 end end
            check(reached == cells, size.key .. " seed " .. seed .. ": every cell reachable")
            check(passages == cells - 1 + g.plazas, size.key .. " seed " .. seed .. ": no loops except inside plazas")
            check(path ~= nil, size.key .. " seed " .. seed .. ": goal reachable")
            local again = Logic.generate(size.key, aspect, seed)
            local same = true
            for i, v in ipairs(g.openH) do if again.openH[i] ~= v then same = false end end
            for i, v in ipairs(g.openV) do if again.openV[i] ~= v then same = false end end
            check(same, size.key .. " seed " .. seed .. ": same seed, same maze")
        end
    end
end

-- Wild fingers (teleports, long dives through walls) never put the pen or a trail point in a blocked place,
-- and the pen never leaves the maze.
for seed = 1, 60 do
    local g = Logic.generate(seed % 2 == 0 and "small" or "medium", 1.4, seed)
    local f = newFinger(g)
    local rnd = Logic.rng(seed * 7)
    for _ = 1, 300 do
        local x, y = (rnd(1000) / 1000) * (g.cols + 2) - 1, (rnd(1000) / 1000) * (g.rows + 2) - 1
        if rnd(3) == 1 then moveTo(g, f, x, y) else Logic.follow(g, x, y) f.x, f.y = x, y end
        if not Logic.free(g, g.hx, g.hy) then check(false, "pen in a blocked place, seed " .. seed) break end
    end
    for i = 1, g.n do
        if not Logic.free(g, g.p[2 * i - 1], g.p[2 * i]) then check(false, "trail point blocked, seed " .. seed) break end
    end
end

-- A straight dive from the start toward the far corner ends at a wall (clamped), not past it.
do
    local g = Logic.generate("medium", 1.4, 3)
    local f = newFinger(g)
    moveTo(g, f, g.cols - 0.5, g.rows - 0.5)
    check(Logic.free(g, g.hx, g.hy), "dive stays in free space")
    check(g.hx < g.cols - 1 or g.hy < g.rows - 1 or g.done, "dive does not cross walls unless it is a straight corridor")
end

-- Following the solution finishes the maze, and the trail stays near the route length.
for _, size in ipairs(Logic.SIZES) do
    local g = Logic.generate(size.key, 1.33, 11)
    local path = Logic.solve(g)
    local f = newFinger(g)
    for i = 2, #path do
        local x, y = cellCenter(g, path[i])
        moveTo(g, f, x, y)
    end
    check(g.done, size.key .. ": walking the solution wins")
    check(g.n <= (#path - 1) / 0.12 * 1.3, size.key .. ": trail length near the route (" .. g.n .. " points, " .. #path .. " cells)")
end

-- Backtracking: walk into a side branch and back out; the trail returns to about where it was.
do
    local rewound = 0
    for seed = 1, 40 do
        local g = Logic.generate("medium", 1.4, seed)
        local path = Logic.solve(g)
        local onRoute = {}
        for _, c in ipairs(path) do onRoute[c] = true end
        -- first route cell (past the start) with an open side branch
        local branchAt, branch
        for i = 3, #path - 2 do
            local c = path[i]
            local cx = c % g.cols
            local cy = (c - cx) / g.cols
            local sides = {
                { c - 1, cx > 0 and Logic.hOpen(g, cx, cy) }, { c + 1, cx < g.cols - 1 and Logic.hOpen(g, cx + 1, cy) },
                { c - g.cols, cy > 0 and Logic.vOpen(g, cx, cy) }, { c + g.cols, cy < g.rows - 1 and Logic.vOpen(g, cx, cy + 1) },
            }
            for _, s in ipairs(sides) do
                if s[2] and not onRoute[s[1]] then branchAt, branch = i, s[1] break end
            end
            if branchAt then break end
        end
        if branchAt then
            local f = newFinger(g)
            for i = 2, branchAt do moveTo(g, f, cellCenter(g, path[i])) end
            local before = g.n
            local bx, by = cellCenter(g, branch)
            moveTo(g, f, bx, by)
            check(g.n > before + 3, "seed " .. seed .. ": the side branch is drawn")
            local jx, jy = cellCenter(g, path[branchAt])
            moveTo(g, f, jx, jy)
            check(g.n <= before + 6, "seed " .. seed .. ": backing out rewinds the trail (" .. before .. " -> " .. g.n .. ")")
            check(not g.done, "seed " .. seed .. ": a rewind is not a win")
            rewound = rewound + 1
        end
    end
    check(rewound >= 20, "enough backtrack cases found (" .. rewound .. ")")
end

-- Touching the old trail elsewhere rewinds to that spot; touching empty space does nothing.
do
    local g = Logic.generate("medium", 1.4, 5)
    local path = Logic.solve(g)
    local f = newFinger(g)
    for i = 2, 8 do moveTo(g, f, cellCenter(g, path[i])) end
    local full = g.n
    local x, y = cellCenter(g, path[4])
    check(Logic.begin(g, x, y, 0.3, 0.5) == "rewind", "touching the trail rewinds")
    check(g.n < full and g.r.erased, "the trail is shorter and the erase is reported")
    local far = Logic.begin(g, g.cols - 0.5, g.rows - 0.5, 0.3, 0.5)
    check(far == "head", "touching far from the trail drives the pen like a joystick")
end

-- Walls clamp per axis: pushing a finger diagonally into a wall slides along it.
do
    local g = Logic.generate("medium", 1.4, 9)
    local f = newFinger(g)
    local before = g.hx + g.hy
    for i = 1, 40 do Logic.follow(g, f.x + i * 0.05, f.y + i * 0.05) end
    check(Logic.free(g, g.hx, g.hy), "diagonal push stays free")
    check(g.hx + g.hy >= before, "pen moved or stayed, never jumped back")
end

-- Save and restore keep the maze and the trail.
do
    local g = Logic.generate("large", 1.5, 21)
    local path = Logic.solve(g)
    local f = newFinger(g)
    for i = 2, math.floor(#path / 2) do moveTo(g, f, cellCenter(g, path[i])) end
    g.elapsed = 123
    local saved = Logic.pack(g)
    local back = Logic.restore(saved)
    check(back ~= nil and back.n == g.n and back.cols == g.cols and back.elapsed == 123, "restore keeps trail and time")
    local same = true
    for i, v in ipairs(g.openH) do if back.openH[i] ~= v then same = false end end
    check(same, "restore rebuilds the same walls")
    check(Logic.free(back, back.hx, back.hy), "restored pen is in free space")
    check(Logic.restore({ cols = 10 }) == nil and Logic.restore(nil) == nil, "a broken save is refused")
end

-- Hot path allocates nothing: the pen going back and forth along one corridor, GC stopped.
do
    local g = Logic.generate("medium", 1.4, 2)
    local f = newFinger(g)
    local path = Logic.solve(g)
    for i = 2, 6 do moveTo(g, f, cellCenter(g, path[i])) end
    local ax, ay = cellCenter(g, path[5])
    local bx, by = cellCenter(g, path[6])
    for i = 1, 200 do Logic.follow(g, i % 2 == 0 and ax or bx, i % 2 == 0 and ay or by) end
    collectgarbage("collect")
    collectgarbage("stop")
    local before = collectgarbage("count")
    for i = 1, 20000 do Logic.follow(g, i % 2 == 0 and ax or bx, i % 2 == 0 and ay or by) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 64, "follow allocates nothing steady-state (" .. string.format("%.1f", grown) .. " KB)")
end

-- Speed: a long trail does not make a pen move slow.
do
    local g = Logic.generate("huge", 1.33, 4)
    local path = Logic.solve(g)
    local f = newFinger(g)
    local t0 = os.clock()
    for i = 2, #path do moveTo(g, f, cellCenter(g, path[i])) end
    local took = os.clock() - t0
    print(string.format("huge solve: %d cells, %d points, %.0f ms", #path, g.n, took * 1000))
    check(took < 2, "walking a huge maze takes under 2 s")
end

if failures == 0 then print("all maze checks passed") else print(failures .. " FAILED") os.exit(1) end
