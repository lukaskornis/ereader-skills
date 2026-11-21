-- Boot guard, installed as patches/1-0-guard.lua so it runs before every other patch.
-- Counts starts that never reach a settled UI; on the third start after two such failures every other
-- patch goes to quarantine. A patch that fails to apply is quarantined on its own. The owner is told once.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local userpatch = require("userpatch")
local DataStorage = require("datastorage")

local SETTLE_S = 10
local MAX_FAILED_STARTS = 2

local patch_dir = DataStorage:getPatchesDir()
local self_name = debug.getinfo(1, "S").source:match("([^/]+)$")
local guard_dir = lfs.currentdir():match("^(.*)/[^/]+$") .. "/guard"
lfs.mkdir(guard_dir)
local starts_path = guard_dir .. "/starts"
local notice_path = guard_dir .. "/notice"

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function writeFile(path, text, mode)
    local f = io.open(path, mode or "w")
    if not f then return end
    f:write(text)
    f:close()
end

local function log(msg)
    logger.warn("guard:", msg)
    writeFile(guard_dir .. "/guard.log", os.date("%m-%d %H:%M:%S ") .. msg .. "\n", "a")
end

local function quarantine(names, why)
    local q = guard_dir .. "/quarantine/" .. os.date("%Y%m%d-%H%M%S") .. "/patches"
    os.execute(string.format("mkdir -p '%s'", q))
    for _, name in ipairs(names) do
        os.rename(patch_dir .. "/" .. name, q .. "/" .. name)
    end
    log(why .. ": " .. table.concat(names, ", ") .. " moved to " .. q)
    writeFile(notice_path, why .. ". Moved out: " .. table.concat(names, ", ") .. ".\n", "a")
end

local failed_starts = tonumber(readFile(starts_path)) or 0
if failed_starts >= MAX_FAILED_STARTS then
    local others = {}
    for entry in lfs.dir(patch_dir) do
        if entry ~= self_name and lfs.attributes(patch_dir .. "/" .. entry, "mode") == "file" then
            table.insert(others, entry)
        end
    end
    if #others > 0 then
        quarantine(others, failed_starts .. " starts in a row never settled")
    end
    failed_starts = 0
end
writeFile(starts_path, tostring(failed_starts + 1))
os.execute("sync")

-- The Wi-Fi keeper normally starts at boot; this covers a boot hook wiped by a firmware update. It runs once.
if lfs.attributes(guard_dir .. "/guard.sh", "mode") == "file" then
    os.execute(string.format("setsid /bin/sh '%s/guard.sh' keep </dev/null >/dev/null 2>&1 &", guard_dir))
end

local function settled()
    os.remove(starts_path)
    local notice = readFile(notice_path)
    if not notice then return end
    os.remove(notice_path)
    local UIManager = require("ui/uimanager")
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{ text = "Guard\n\n" .. notice })
end

local applyPatches = userpatch.applyPatches
userpatch.applyPatches = function(priority)
    applyPatches(priority)
    if priority ~= userpatch.late then return end
    local failed = {}
    for name, ok in pairs(userpatch.execution_status) do
        if ok == false then table.insert(failed, name) end
    end
    if #failed > 0 then
        table.sort(failed)
        quarantine(failed, "Patch failed to apply")
    end
    require("ui/uimanager"):scheduleIn(SETTLE_S, function()
        local ok, err = pcall(settled)
        if not ok then log("settle: " .. tostring(err)) end
    end)
end
