--[[
* QuestHelper - Records of Eminence.
*
* The server sends:
*   0x111  active records: 64 u32 from byte 0x04; each is a 12-bit record id and a 20-bit
*          progress count. Slots 0-29 are the records you took; slot 63 is the timed record.
*   0x112  completed records: 128 bytes of bits from byte 0x04, and at 0x84 a u16 page
*          (0-3); page p covers record ids p*1024 .. p*1024+1023, bit (id % 8) of byte id/8.
* Layout from LandSandBoat (src/map/packets/s2c/0x111_roe_activelog, 0x112_roe_log) and
* atom0s XiPackets. Servers that turn RoE off (main.ENABLE_ROE) send neither.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local roe = {
    records = {},      -- list from data/roe.lua
    by_id   = {},
    cats    = {},      -- category names in data order
};

roe.PACKET_ACTIVE = 0x111;
roe.PACKET_LOG    = 0x112;
roe.ACTIVE_LAST   = 0x04 + 64 * 4;      -- last byte (exclusive) of the active payload
roe.LOG_LAST      = 0x84 + 2;           -- last byte (exclusive) of the log payload incl. page

function roe.load()
    local ok, data = pcall(require, 'data.roe');
    if (not ok or type(data) ~= 'table') then data = {}; end
    roe.records, roe.by_id, roe.cats = {}, {}, {};
    local seen = {};
    for _, r in ipairs(data) do
        r.flags_set = {};
        for _, f in ipairs(r.flags or {}) do r.flags_set[f] = true; end
        r.search = (r.name .. ' ' .. r.cat .. ' ' .. table.concat(r.zones or {}, ' ')):lower();
        roe.records[#roe.records + 1] = r;
        roe.by_id[r.id] = r;
        if (not seen[r.cat]) then
            seen[r.cat] = true;
            roe.cats[#roe.cats + 1] = r.cat;
        end
    end
end

function roe.new_state()
    return {
        active   = {},    -- list of { id, progress, timed }
        progress = {},    -- [id] = progress for active records
        complete = {},    -- [id] = true
        has_active = false,
        pages    = {},    -- [page] = true once that completion page arrived
    };
end

local function u32(s, i)
    local a, b, c, d = s:byte(i, i + 3);
    return (a or 0) + (b or 0) * 256 + (c or 0) * 65536 + (d or 0) * 16777216;
end

-- packet: the whole packet as a string (header included).
function roe.apply_active(state, packet)
    state.active, state.progress = {}, {};
    for slot = 0, 63 do
        local v = u32(packet, 0x04 + slot * 4 + 1);
        local id = v % 4096;
        local count = math.floor(v / 4096);
        if (id ~= 0) then
            state.active[#state.active + 1] = { id = id, progress = count, timed = slot == 63 };
            state.progress[id] = count;
        end
    end
    state.has_active = true;
end

function roe.apply_log(state, packet)
    local page = packet:byte(0x84 + 1) or 0;
    if (page > 3) then return nil; end
    local base = page * 1024;
    for j = 0, 127 do
        local byte = packet:byte(0x04 + j + 1) or 0;
        for b = 0, 7 do
            local id = base + j * 8 + b;
            if (byte % 2 == 1) then
                state.complete[id] = true;
            else
                state.complete[id] = nil;
            end
            byte = math.floor(byte / 2);
        end
    end
    state.pages[page] = true;
    return page;
end

function roe.has_data(state)
    return state.has_active or next(state.pages) ~= nil;
end

-- 'current' (taken, in progress), 'complete', or 'open'.
function roe.status(state, id)
    if (state.progress[id] ~= nil) then return 'current'; end
    if (state.complete[id]) then return 'complete'; end
    return 'open';
end

--[[
* Filters records. opts: { query, status ('any'|'current'|'complete'|'open'), cat, limit }
--]]
function roe.search(state, opts)
    opts = opts or {};
    local words = {};
    for w in (opts.query or ''):lower():gmatch('%S+') do words[#words + 1] = w; end
    local out, total = {}, 0;
    local list = roe.records;
    if (opts.status == 'current') then
        -- In the order the server lists them (the in-game order).
        list = {};
        for _, a in ipairs(state.active) do
            list[#list + 1] = roe.by_id[a.id] or { id = a.id, name = ('Record %d'):format(a.id), cat = 'Unknown', goal = 1, flags_set = {}, search = '', unknown = true };
        end
    end
    for _, r in ipairs(list) do
        local ok = (opts.cat == nil or r.cat == opts.cat);
        if (ok and opts.status ~= nil and opts.status ~= 'any' and opts.status ~= 'current') then
            ok = roe.status(state, r.id) == opts.status;
        end
        if (ok) then
            for _, w in ipairs(words) do
                if (not r.search:find(w, 1, true) and tostring(r.id) ~= w) then ok = false; break; end
            end
        end
        if (ok) then
            total = total + 1;
            if (opts.limit == nil or #out < opts.limit) then out[#out + 1] = r; end
        end
    end
    return out, total;
end

-- One-line reward summary.
function roe.reward_text(r, item_name)
    local rw = r.reward or {};
    local parts = {};
    if (rw.sparks) then parts[#parts + 1] = ('%d sparks'):format(rw.sparks); end
    if (rw.exp) then parts[#parts + 1] = ('%d EXP'):format(rw.exp); end
    if (rw.accolades) then parts[#parts + 1] = ('%d accolades'):format(rw.accolades); end
    if (rw.capacity) then parts[#parts + 1] = ('%d CP'):format(rw.capacity); end
    for _, it in ipairs(rw.items or {}) do
        local name = (item_name and it.id and item_name(it.id)) or it.name;
        parts[#parts + 1] = it.count > 1 and ('%s x%d'):format(name, it.count) or name;
    end
    for _, ki in ipairs(rw.keyitems or {}) do parts[#parts + 1] = ki .. ' (key item)'; end
    return table.concat(parts, ', ');
end

roe.MAX_ACTIVE = 30;

-- Records the server will not let you take: timed ones, and completed ones that do not repeat.
function roe.can_take(state, r)
    if (r == nil) then return false, 'unknown record'; end
    if (state.progress[r.id] ~= nil) then return false, 'already in progress'; end
    local f = r.flags_set or {};
    if (f.timed) then return false, 'timed records are given by the server, not taken'; end
    if (state.complete[r.id] and not (f['repeat'] or f.daily or f.weekly or f.monthly or f.unity)) then
        return false, 'already completed and not repeatable';
    end
    local n = 0;
    for _, a in ipairs(state.active) do if (not a.timed) then n = n + 1; end end
    if (n >= roe.MAX_ACTIVE) then return false, ('all %d slots are in use'):format(roe.MAX_ACTIVE); end
    return true;
end

function roe.slots_used(state)
    local n = 0;
    for _, a in ipairs(state.active) do if (not a.timed) then n = n + 1; end end
    return n;
end

-- Builds the client packet 0x10C (take) or 0x10D (drop): header, u16 record id, u16 padding.
function roe.packet(id, record_id)
    local size = 2;   -- in 4-byte words
    local hdr = (id % 512) + size * 512;
    return { hdr % 256, math.floor(hdr / 256), 0, 0, record_id % 256, math.floor(record_id / 256), 0, 0 };
end

local function send(id, record_id)
    local ok, err = pcall(function ()
        AshitaCore:GetPacketManager():AddOutgoingPacket(id, roe.packet(id, record_id));
    end);
    return ok, err;
end

function roe.take(record_id) return send(0x10C, record_id); end
function roe.drop(record_id) return send(0x10D, record_id); end

-------------------------------------------------------------------------------
-- Sparks, deeds, unity accolades and the completed count.
--   0x110 (unity):        u24 sparks at 0x04, u16 deeds at 0x08 (sent at login and on take/drop)
--   0x113 (currencies 1): i32 sparks at 0x74, i32 unity accolades at 0xE4, u16 deeds at 0xF8
--                         (sent when the client asks with 0x10F, as the Currencies menu does)
-------------------------------------------------------------------------------
roe.PACKET_UNITY      = 0x110;
roe.PACKET_CURRENCIES = 0x113;
roe.UNITY_LAST        = 0x0A;
roe.CURRENCIES_LAST   = 0xFC;

local function u16(s, i)
    local a, b = s:byte(i, i + 1);
    return (a or 0) + (b or 0) * 256;
end

function roe.apply_unity(state, packet)
    if (#packet < roe.UNITY_LAST) then return; end
    state.sparks = u32(packet, 0x04 + 1) % 16777216;
    state.deeds = u16(packet, 0x08 + 1);
end

function roe.apply_currencies(state, packet)
    if (#packet < roe.CURRENCIES_LAST) then return; end
    state.sparks = u32(packet, 0x74 + 1);
    state.accolades = u32(packet, 0xE4 + 1);
    state.deeds = u16(packet, 0xF8 + 1);
    state.currencies_at = os.time();
end

-- As the game counts it: every completed record except hidden ones.
function roe.completed_count(state)
    local n = 0;
    for id in pairs(state.complete) do
        local r = roe.by_id[id];
        if (not (r and r.flags_set and r.flags_set.hidden)) then n = n + 1; end
    end
    return n;
end

-- Asks the server for the currencies (0x10F, header only), at most once every 5 minutes.
local last_request = nil;
function roe.request_currencies()
    local now = os.time();
    if (last_request ~= nil and now - last_request < 300) then return false; end
    last_request = now;
    local ok = pcall(function ()
        AshitaCore:GetPacketManager():AddOutgoingPacket(0x10F, { 0x0F, 0x03, 0x00, 0x00 });
    end);
    return ok;
end

return roe;
