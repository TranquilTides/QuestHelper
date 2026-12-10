--[[
* QuestHelper - log definitions.
*
* Quest log and mission log ids, display names and the 'Port' values the server
* uses in packet 0x056 (GP_SERV_COMMAND_MISSION).
*
* Sources:
*   - atom0s XiPackets: https://github.com/atom0s/XiPackets/tree/main/world/server/0x0056
*   - LandSandBoat: src/map/enums/quest_log.h, src/map/enums/mission_log.h,
*                   src/map/packets/s2c/0x056_mission*.cpp
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local logs = {};

-- Quest logs. 'id' matches the 'log' field in data/quests.lua.
-- current/complete are the 0x056 Port values carrying the in-progress / completed bitfields.
-- 'bits' is how many bits of the 32 byte payload are quest flags for that log.
logs.quests = {
    { id = 0,  key = 'sandoria',   name = 'San d\'Oria',      current = 0x0050, complete = 0x0090, bits = 256 },
    { id = 1,  key = 'bastok',     name = 'Bastok',           current = 0x0058, complete = 0x0098, bits = 256 },
    { id = 2,  key = 'windurst',   name = 'Windurst',         current = 0x0060, complete = 0x00A0, bits = 256 },
    { id = 3,  key = 'jeuno',      name = 'Jeuno',            current = 0x0068, complete = 0x00A8, bits = 256 },
    { id = 4,  key = 'otherAreas', name = 'Other Areas',      current = 0x0070, complete = 0x00B0, bits = 256 },
    { id = 5,  key = 'outlands',   name = 'Outlands',         current = 0x0078, complete = 0x00B8, bits = 256 },
    -- Aht Urhgan shares its packets with Assault / ToAU / WotG / Campaign data in the
    -- upper 16 bytes, so only the first 128 bits are quest flags.
    { id = 6,  key = 'ahtUrhgan',  name = 'Aht Urhgan',       current = 0x0080, complete = 0x00C0, bits = 128 },
    { id = 7,  key = 'crystalWar', name = 'Crystal War',      current = 0x0088, complete = 0x00C8, bits = 256 },
    { id = 8,  key = 'abyssea',    name = 'Abyssea',          current = 0x00E0, complete = 0x00E8, bits = 256 },
    { id = 9,  key = 'adoulin',    name = 'Adoulin',          current = 0x00F0, complete = 0x00F8, bits = 256 },
    { id = 10, key = 'coalition',  name = 'Coalition',        current = 0x0100, complete = 0x0108, bits = 256 },
};

-- Mission logs. 'id' matches the 'log' field in data/missions.lua.
logs.missions = {
    { id = 0,  key = 'sandoria', name = 'San d\'Oria',                 short = 'San d\'Oria', exp = 'base' },
    { id = 1,  key = 'bastok',   name = 'Bastok',                      short = 'Bastok', exp = 'base' },
    { id = 2,  key = 'windurst', name = 'Windurst',                    short = 'Windurst', exp = 'base' },
    { id = 3,  key = 'zilart',   name = 'Rise of the Zilart',          short = 'RoZ', exp = 'rotz' },
    { id = 6,  key = 'cop',      name = 'Chains of Promathia',         short = 'CoP', exp = 'cop' },
    { id = 4,  key = 'toau',     name = 'Treasures of Aht Urhgan',     short = 'ToAU', exp = 'toau' },
    { id = 5,  key = 'wotg',     name = 'Wings of the Goddess',        short = 'WotG', exp = 'wotg' },
    { id = 9,  key = 'acp',      name = 'A Crystalline Prophecy',      short = 'ACP', exp = 'acp' },
    { id = 10, key = 'amk',      name = 'A Moogle Kupo d\'Etat',       short = 'AMK', exp = 'amk' },
    { id = 11, key = 'asa',      name = 'A Shantotto Ascension',       short = 'ASA', exp = 'asa' },
    { id = 12, key = 'soa',      name = 'Seekers of Adoulin',          short = 'SoA', exp = 'soa' },
    { id = 13, key = 'rov',      name = 'Rhapsodies of Vana\'diel',    short = 'RoV', exp = 'rov' },
    { id = 14, key = 'tvr',      name = 'The Voracious Resurgence',    short = 'TVR', exp = 'tvr' },
    { id = 7,  key = 'assault',  name = 'Assault',                     short = 'Assault', exp = 'toau' },
    { id = 8,  key = 'campaign', name = 'Campaign',                    short = 'Campaign', exp = 'wotg' },
};

-- Special 0x056 ports.
logs.PORT_MISSIONS          = 0xFFFF; -- current nation/expansion missions
logs.PORT_TVR               = 0xFFFE; -- The Voracious Resurgence
logs.PORT_MISSIONS_COMPLETE = 0x00D0; -- completed nation + Zilart missions
logs.PORT_TOAU_WOTG_DONE    = 0x00D8; -- completed ToAU + WotG missions
logs.PORT_CAMPAIGN_DONE_1   = 0x0030; -- completed Campaign ops 0-255   (not used yet)
logs.PORT_CAMPAIGN_DONE_2   = 0x0038; -- completed Campaign ops 256-511 (not used yet)

-- Expansions, oldest first. 'key' matches the 'exp' field in data/*.lua.
-- 'era75' marks content released while the level cap was 75 (before Abyssea).
logs.expansions = {
    { key = 'base',    name = 'Original (city and area quests, nation missions)', era75 = true },
    { key = 'rotz',    name = 'Rise of the Zilart',          era75 = true },
    { key = 'cop',     name = 'Chains of Promathia',         era75 = true },
    { key = 'toau',    name = 'Treasures of Aht Urhgan',     era75 = true },
    { key = 'wotg',    name = 'Wings of the Goddess',        era75 = true },
    { key = 'acp',     name = 'A Crystalline Prophecy',      era75 = true },
    { key = 'amk',     name = 'A Moogle Kupo d\'Etat',       era75 = true },
    { key = 'asa',     name = 'A Shantotto Ascension',       era75 = true },
    { key = 'abyssea', name = 'Abyssea (and Voidwatch)',     era75 = false },
    { key = 'soa',     name = 'Seekers of Adoulin',          era75 = false },
    { key = 'rov',     name = 'Rhapsodies of Vana\'diel',    era75 = false },
    { key = 'tvr',     name = 'The Voracious Resurgence',    era75 = false },
};

logs.expansion_by_key = {};
for _, x in ipairs(logs.expansions) do
    logs.expansion_by_key[x.key] = x;
end

-- Maps a wiki "Expansion=" value to a key (nil when unknown or empty).
local WIKI_EXPANSION = {
    { 'zilart', 'rotz' }, { 'roz', 'rotz' }, { 'promathia', 'cop' }, { 'cop', 'cop' },
    { 'aht urhgan', 'toau' }, { 'toau', 'toau' }, { 'goddess', 'wotg' }, { 'wotg', 'wotg' },
    { 'crystalline', 'acp' }, { 'acp', 'acp' }, { 'moogle', 'amk' }, { 'amk', 'amk' },
    { 'shantotto', 'asa' }, { 'asa', 'asa' }, { 'abyssea', 'abyssea' }, { 'voidwatch', 'abyssea' },
    { 'adoulin', 'soa' }, { 'soa', 'soa' }, { 'rhapsodies', 'rov' }, { 'rov', 'rov' },
    { 'voracious', 'tvr' }, { 'tvr', 'tvr' },
};
function logs.expansion_from_wiki(value)
    if (type(value) ~= 'string') then return nil; end
    local v = value:lower();
    for _, m in ipairs(WIKI_EXPANSION) do
        if (v:find(m[1], 1, true)) then return m[2]; end
    end
    return nil;
end

-- Lookup helpers.
logs.quest_by_id = {};
logs.quest_by_port = {};
for _, l in ipairs(logs.quests) do
    logs.quest_by_id[l.id] = l;
    logs.quest_by_port[l.current]  = { log = l, kind = 'current' };
    logs.quest_by_port[l.complete] = { log = l, kind = 'complete' };
end

logs.mission_by_id = {};
for _, l in ipairs(logs.missions) do
    logs.mission_by_id[l.id] = l;
end

return logs;
