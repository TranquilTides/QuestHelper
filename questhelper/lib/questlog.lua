--[[
* QuestHelper - quest and mission log state.
*
* Decodes the server's quest/mission log packet (incoming 0x056) into a simple
* state table. The server sends one 0x056 per log "port" when you log in or zone,
* and again whenever a quest or mission changes.
*
* Each payload is the 36 bytes starting at packet offset 0x04:
*   bytes  0..31 : data (bitfields or mission values, depending on port)
*   bytes 32..33 : port (uint16)
*
* Payloads are cached per character (see questhelper.lua) so the log is
* available right after the addon loads, before the next zone.
*
* Packet layout source: LandSandBoat src/map/packets/s2c/0x056_mission*.{h,cpp}
* and atom0s XiPackets (world/server/0x0056).
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local logs = require('lib.logs');

local questlog = {};

local NONE16 = 0xFFFF;
local NONE32 = 0xFFFFFFFF;

-- Little-endian readers over a Lua string (0-based offsets).
local function u8(s, off)
    return s:byte(off + 1) or 0;
end

local function u16(s, off)
    return u8(s, off) + u8(s, off + 1) * 0x100;
end

local function u32(s, off)
    return u16(s, off) + u16(s, off + 2) * 0x10000;
end

-- Returns a set of bit indexes that are set in s[off .. off + nbits/8).
local function bitset(s, off, nbits, base)
    local set = {};
    base = base or 0;
    for byte_index = 0, (nbits / 8) - 1 do
        local b = u8(s, off + byte_index);
        if (b ~= 0) then
            for bit_index = 0, 7 do
                if (b % 2 == 1) then
                    set[base + byte_index * 8 + bit_index] = true;
                end
                b = math.floor(b / 2);
            end
        end
    end
    return set;
end

questlog.u16 = u16;
questlog.u32 = u32;
questlog.bitset = bitset;

--[[
* Creates an empty log state.
--]]
function questlog.new_state()
    local state = {
        nation   = nil,   -- 0 San d'Oria, 1 Bastok, 2 Windurst
        quests   = {},    -- [log id] = { current = {id=true}, complete = {id=true} }
        missions = {},    -- [log id] = { current = id or nil, complete = {id=true}, progress = bool }
        ports    = {},    -- [port] = true for every port seen
        raw      = {},    -- [name] = raw value, for /qh debug
    };
    for _, l in ipairs(logs.quests) do
        state.quests[l.id] = { current = {}, complete = {} };
    end
    for _, l in ipairs(logs.missions) do
        state.missions[l.id] = { current = nil, complete = {}, progress = false };
    end
    return state;
end

local function set_current(state, log_id, value, none_value)
    local m = state.missions[log_id];
    if (value == nil or value == none_value or value == NONE16 or value == NONE32) then
        m.current = nil;
    else
        m.current = value;
    end
end

-- Expansions whose 0x056 value is "current mission", where every lower mission id is done.
local function set_progress(state, log_id, value)
    set_current(state, log_id, value);
    state.missions[log_id].progress = true;
end

--[[
* Applies one 36 byte payload (packet bytes 0x04..0x27) to the state.
*
* @param {table} state - State from questlog.new_state().
* @param {string} payload - The payload bytes.
* @return {number|nil} The port that was applied, or nil if the payload was ignored.
--]]
function questlog.apply(state, payload)
    if (type(payload) ~= 'string' or #payload < 34) then
        return nil;
    end

    local port = u16(payload, 32);
    state.ports[port] = true;

    -- Quest log bitfields.
    local q = logs.quest_by_port[port];
    if (q ~= nil) then
        state.quests[q.log.id][q.kind] = bitset(payload, 0, q.log.bits);

        -- Aht Urhgan ports also carry Assault / ToAU / WotG / Campaign data.
        if (q.log.key == 'ahtUrhgan') then
            if (q.kind == 'current') then
                -- Assault and Campaign report 0 when no operation is active.
                set_current(state, 7, u32(payload, 16), 0); -- Assault
                set_current(state, 4, u32(payload, 20));    -- ToAU
                set_current(state, 5, u32(payload, 24));    -- WotG
                set_current(state, 8, u32(payload, 28), 0); -- Campaign
                state.raw.toau = u32(payload, 20);
                state.raw.wotg = u32(payload, 24);
            else
                state.missions[7].complete = bitset(payload, 16, 128); -- Assault
            end
        end
        return port;
    end

    if (port == logs.PORT_MISSIONS) then
        -- uint32 Nation, NationMission, RotZ, CoP, CoP2; uint16 Addons, TalesBeginning;
        -- uint32 SoA, RoV.
        local nation = u32(payload, 0);
        if (nation <= 2) then
            state.nation = nation;
            for n = 0, 2 do
                if (n ~= nation) then
                    state.missions[n].current = nil;
                end
            end
            set_current(state, nation, u32(payload, 4));
        end

        set_current(state, 3, u32(payload, 8));    -- Rise of the Zilart
        set_progress(state, 6, u32(payload, 12));  -- Chains of Promathia

        local addons = u16(payload, 20);
        set_progress(state, 9,  addons % 16);                      -- ACP
        set_progress(state, 10, math.floor(addons / 16) % 16);     -- AMK
        set_progress(state, 11, math.floor(addons / 256) % 16);    -- ASA

        local tales = u16(payload, 22);
        local soa = u32(payload, 24);
        local rov = u32(payload, 28);

        -- GUESS: values below the offsets mean "not started". Offsets come from
        -- LandSandBoat (SoA = id * 2 + 0x6E, RoV = id + 0x6C); not yet confirmed on retail.
        if (soa >= 0x6E) then
            set_progress(state, 12, math.floor((soa - 0x6E) / 2));
        else
            set_progress(state, 12, nil);
        end
        if (rov >= 0x6C) then
            set_progress(state, 13, rov - 0x6C);
        else
            set_progress(state, 13, nil);
        end

        state.raw.nation_mission = u32(payload, 4);
        state.raw.rotz = u32(payload, 8);
        state.raw.cop  = u32(payload, 12);
        state.raw.cop2 = u32(payload, 16);
        state.raw.addons = addons;
        state.raw.tales = tales;
        state.raw.soa = soa;
        state.raw.rov = rov;
        return port;
    end

    if (port == logs.PORT_TVR) then
        -- GUESS: TVR is not implemented in LandSandBoat; per XiPackets the value is the
        -- current mission (0 = none, 999 = finished the original line).
        local tvr = u32(payload, 0);
        state.raw.tvr = tvr;
        set_progress(state, 14, tvr ~= 0 and tvr or nil);
        return port;
    end

    if (port == logs.PORT_MISSIONS_COMPLETE) then
        -- 64 bits each for San d'Oria, Bastok, Windurst, Zilart.
        for log_id = 0, 3 do
            state.missions[log_id].complete = bitset(payload, log_id * 8, 64);
        end
        return port;
    end

    if (port == logs.PORT_TOAU_WOTG_DONE) then
        state.missions[4].complete = bitset(payload, 0, 64);
        state.missions[5].complete = bitset(payload, 8, 64);
        return port;
    end

    return nil;
end

--[[
* Status of a quest: 'current', 'complete' or nil.
--]]
function questlog.quest_status(state, log_id, id)
    local q = state.quests[log_id];
    if (q == nil) then return nil; end
    if (q.current[id]) then return 'current'; end
    if (q.complete[id]) then return 'complete'; end
    return nil;
end

--[[
* Status of a mission: 'current', 'complete' or nil.
--]]
function questlog.mission_status(state, log_id, id)
    local m = state.missions[log_id];
    if (m == nil) then return nil; end
    if (m.current ~= nil and m.current == id) then return 'current'; end
    if (m.complete[id]) then return 'complete'; end
    if (m.progress and m.current ~= nil and id < m.current) then return 'complete'; end
    return nil;
end

--[[
* True once any quest or mission data has been received.
--]]
function questlog.has_data(state)
    return next(state.ports) ~= nil;
end

--[[
* Payload <-> hex helpers for the per-character cache.
--]]
function questlog.to_hex(s)
    return (s:gsub('.', function (c) return string.format('%02X', c:byte()); end));
end

function questlog.from_hex(h)
    return (h:gsub('%x%x', function (x) return string.char(tonumber(x, 16)); end));
end

return questlog;
