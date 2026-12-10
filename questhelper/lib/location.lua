--[[
* QuestHelper - where a walkthrough step happens.
*
* Reads a step's text, its nested lines and its links for:
*   - the zone: a linked page or a phrase that is a zone name, or the zone of a linked NPC
*     from the server data; otherwise the zone of the nearest earlier step;
*   - the map number ("Map 3", "map 2");
*   - the grid square ("(J-6)", "(D/E-5)", "(J-11/12)") on FFXI's A-P by 1-15 map grid;
*   - the NPC it names, when the server data knows that NPC.
* All of this is a reading of the wiki text, so it can miss or be wrong.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local location = {};

-- Zone names, lower case -> display name. Filled from the game's resources at runtime;
-- tests can call location.set_zones.
local zones = nil;
local zone_list = nil;   -- names sorted longest first, for scanning text

function location.set_zones(names)
    zones, zone_list = {}, {};
    for _, n in ipairs(names) do
        if (type(n) == 'string' and #n >= 4) then
            local key = n:lower();
            if (zones[key] == nil) then
                zones[key] = n;
                zone_list[#zone_list + 1] = key;
            end
        end
    end
    table.sort(zone_list, function (a, b) return #a > #b; end);
end

local function load_zones()
    if (zones ~= nil) then return; end
    local names = {};
    pcall(function ()
        local rm = AshitaCore:GetResourceManager();
        for id = 0, 1023 do
            local n = rm:GetString('zones.names', id);
            if (n ~= nil and n ~= '' and n ~= 'unknown') then names[#names + 1] = n; end
        end
    end);
    location.set_zones(names);
end

local function zone_name_of(id)
    local ok, name = pcall(function ()
        return AshitaCore:GetResourceManager():GetString('zones.names', id);
    end);
    if (ok and name ~= nil and name ~= '') then return name; end
    return nil;
end
location.zone_name_of = zone_name_of;

-- Grid square: "(J-6)", "(D/E-5)" -> D-5, "(J-11/12)" -> J-11, "J-6" after "at"/"to".
function location.grid(text)
    local patterns = {
        '%(([A-Pa-p])%s*/?%s*[A-Pa-p]?%s*%-%s*(%d%d?)',
        '[Aa]t%s+([A-P])%s*%-%s*(%d%d?)%f[%D]',
        '[Tt]o%s+([A-P])%s*%-%s*(%d%d?)%f[%D]',
        '%f[%w]([A-P])%-(%d%d?)%f[%D]',
    };
    for _, p in ipairs(patterns) do
        local col, row = text:match(p);
        if (col ~= nil) then
            row = tonumber(row);
            if (row ~= nil and row >= 1 and row <= 15) then
                col = col:upper();
                return { col = col:byte() - 64, row = row, label = ('%s-%d'):format(col, row) };
            end
        end
    end
    return nil;
end

function location.map_number(text)
    local n = text:match('[Mm]ap%s*#?%s*(%d+)');
    return n and tonumber(n) or nil;
end

-- The zone a piece of text and its links talk about.
local function zone_in(text, links)
    for _, lk in ipairs(links or {}) do
        local z = zones[lk:lower()];
        if (z ~= nil) then return z; end
    end
    local low = text:lower();
    for _, key in ipairs(zone_list) do
        local s, e = low:find(key, 1, true);
        if (s ~= nil) then
            -- whole words only ("Norg" must not match inside "Norgish")
            local before, after = low:sub(s - 1, s - 1), low:sub(e + 1, e + 1);
            if (not before:match('%w') and not after:match('%w')) then return zones[key]; end
        end
    end
    return nil;
end

local function npc_in(e, text, links)
    if (e == nil or e.npcs == nil) then return nil; end
    local low = text:lower();
    for _, npc in ipairs(e.npcs) do
        local name = npc.name:gsub('%s*%b()', ''):lower();
        if (#name >= 3) then
            for _, lk in ipairs(links or {}) do
                if (lk:lower() == name) then return npc; end
            end
            if (low:find(name, 1, true)) then return npc; end
        end
    end
    return nil;
end

--[[
* Location of every step of a parsed page. Cached on the page.
*
* @return {table} [step index] = { zone, zone_from, map, grid, npc } (fields may be nil)
--]]
function location.for_page(page, e)
    if (page == nil) then return {}; end
    if (page.locations ~= nil) then return page.locations; end
    load_zones();
    local out = {};
    local last_zone = nil;
    for i, st in ipairs(page.steps or {}) do
        local text = st.text .. '\n' .. table.concat(st.sub or {}, '\n');
        local loc = {};
        loc.grid = location.grid(text);
        loc.map = location.map_number(text);
        local npc = npc_in(e, text, st.links);
        if (npc ~= nil) then
            loc.npc = npc.name:gsub('%s*%b()', '');
        end
        loc.zone = zone_in(text, st.links);
        if (loc.zone ~= nil) then
            loc.zone_from = 'step';
        elseif (npc ~= nil) then
            loc.zone = zone_name_of(npc.zone);
            loc.zone_from = loc.zone and 'npc' or nil;
        end
        if (i == 1 and loc.zone == nil and page.fields ~= nil and page.fields['Start'] ~= nil) then
            -- The page header's start NPC ("Some Npc - Southern San d'Oria (F-8)").
            local start = page.fields['Start'];
            loc.zone = zone_in(start, nil);
            if (loc.zone ~= nil) then
                loc.zone_from = 'start';
                loc.grid = loc.grid or location.grid(start);
            end
        end
        if (loc.zone == nil and last_zone ~= nil) then
            loc.zone = last_zone;
            loc.zone_from = 'earlier';
        end
        if (loc.zone ~= nil) then last_zone = loc.zone; end
        out[i] = loc;
    end
    page.locations = out;
    return out;
end

--[[
* A step's location with what the wiki says about the NPCs and monsters it links to
* (their own pages give zone and position). Cached on the page once every lookup is done.
*
* @param {function} place_fn - title -> { state, zone, position, kind } (wiki.place)
* @return {table} loc, {boolean} still looking things up
--]]
local MAX_LOOKUPS = 6;

function location.resolve(page, e, i, place_fn)
    page.resolved = page.resolved or {};
    if (page.resolved[i] ~= nil) then return page.resolved[i], false; end
    local base = location.for_page(page, e)[i] or {};
    local st = page.steps[i];
    if (st == nil or place_fn == nil) then return base, false; end

    local pending, found, n = false, nil, 0;
    local seen = {};
    for _, lk in ipairs(st.links or {}) do
        local key = lk:lower();
        if (n >= MAX_LOOKUPS) then break; end
        if (not seen[key] and zones[key] == nil and not lk:find(':', 1, true)) then
            seen[key] = true;
            n = n + 1;
            local p = place_fn(lk);
            if (p == nil or p.state ~= 'ready') then
                pending = true;
            elseif (p.zone ~= nil and found == nil) then
                found = { name = lk, zone = p.zone, position = p.position, kind = p.kind };
                break;
            end
        end
    end

    local loc = {};
    for k, v in pairs(base) do loc[k] = v; end
    if (found ~= nil) then
        loc.zone = found.zone;
        loc.zone_from = 'wiki';
        loc.wiki_name = found.name;
        loc.wiki_kind = found.kind;
        loc.position = found.position;
        if (found.position ~= nil) then
            loc.grid = loc.grid or location.grid(found.position);
            loc.map = loc.map or location.map_number(found.position);
        end
        if (found.kind == 'npc') then loc.npc = found.name; end
    end
    if (not pending) then page.resolved[i] = loc; end
    return loc, pending;
end

-- True when a location has anything worth showing.
function location.has(loc)
    return loc ~= nil and (loc.zone ~= nil or loc.grid ~= nil or loc.map ~= nil or loc.npc ~= nil);
end

return location;
