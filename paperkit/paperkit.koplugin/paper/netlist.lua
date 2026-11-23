-- The Wi-Fi Networks page's pure parts, no KOReader requires: `luajit paperkit/netlist_test.lua`.
-- Entries are KOReader's scan results ({ ssid, bssid, flags, signal_quality, password, connected }).
local NetList = {}

-- Signal quality (0-100) as bars 0-3: NetworkManager's strength bars (KOReader's list uses them too) with its two
-- weakest steps merged, since the icon set has a dot and three arcs.
function NetList.bars(quality)
    quality = quality or 0
    if quality > 55 then return 3 end
    if quality > 30 then return 2 end
    if quality > 5 then return 1 end
    return 0
end

function NetList.icon(quality)
    local n = NetList.bars(quality)
    return n == 3 and "wifi" or "wifi-" .. n
end

-- Open networks have no key flags; WEP is shown locked but can't be joined (KOReader's backend has no WEP).
function NetList.secured(flags)
    flags = flags or ""
    return flags:find("WPA", 1, true) ~= nil or flags:find("WEP", 1, true) ~= nil or flags:find("SAE", 1, true) ~= nil
end

function NetList.known(net) return net.password ~= nil end

-- What a tap does: "connect" (open or saved), "password" (secured and unknown), "unsupported" (WEP), "connected".
function NetList.action(net)
    if net.connected then return "connected" end
    local flags = net.flags or ""
    if flags:find("WEP", 1, true) then return "unsupported" end
    if NetList.known(net) or not NetList.secured(flags) then return "connect" end
    return "password"
end

-- One row per name: a scan lists every access point, so a mesh or a dual-band router repeats its name. The row
-- keeps the strongest one, connected if any of them is; hidden (nameless) networks drop, they can't be picked.
-- Order: connected first, then strongest, then by name, so equal signals never swap places between scans.
function NetList.rows(list)
    local by, rows = {}, {}
    for _, n in ipairs(list or {}) do
        if n.ssid and n.ssid ~= "" then
            local row = by[n.ssid]
            if not row then
                row = {}
                by[n.ssid] = row
                rows[#rows + 1] = row
            end
            if not row.net or (n.signal_quality or 0) > (row.net.signal_quality or 0) then
                local was = row.net
                row.net = n
                if was then n.connected = n.connected or was.connected; n.password = n.password or was.password end
            elseif n.connected then
                row.net.connected = true
            end
        end
    end
    local out = {}
    for i, r in ipairs(rows) do out[i] = r.net end
    table.sort(out, function(a, b)
        if (a.connected and true or false) ~= (b.connected and true or false) then return a.connected == true end
        local qa, qb = a.signal_quality or 0, b.signal_quality or 0
        if qa ~= qb then return qa > qb end
        return a.ssid < b.ssid
    end)
    return out
end

-- Marks ssid as the connected one (nil: none) after a connect or forget, so the list is right without a rescan.
function NetList.markConnected(list, ssid)
    for _, n in ipairs(list) do n.connected = ssid ~= nil and n.ssid == ssid or nil end
end

return NetList
