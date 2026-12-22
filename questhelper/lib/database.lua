--[[
* QuestHelper - bundled quest/mission database and search.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local logs = require('lib.logs');

local database = {
    quests   = {},  -- list of entries
    missions = {},  -- list of entries
    by_key   = {},  -- ['q:<log>:<id>'] / ['m:<log>:<id>'] = entry
};

local function key(kind, log, id)
    return ('%s:%d:%d'):format(kind, log, id);
end
database.key = key;

local function safe_require(name)
    local ok, mod = pcall(require, name);
    if (ok and type(mod) == 'table') then
        return mod;
    end
    return {};
end

local function build_search_text(e)
    local parts = { e.name, e.log_name, e.label or '' };
    for _, npc in ipairs(e.npcs or {}) do
        parts[#parts + 1] = npc.name;
    end
    return table.concat(parts, ' '):lower();
end

--[[
* Gives every entry its place in progression order (e.order): quests first, log by log, each log in
* the order of data/order.lua; then missions, log by log, in story order (their ids).
--]]
local function assign_order()
    local listed = safe_require('data.order');
    local n = 0;
    local function place(e)
        if (e ~= nil and e.order == nil) then
            n = n + 1;
            e.order = n;
        end
    end

    for _, l in ipairs(logs.quests) do
        for _, id in ipairs(listed[l.id] or {}) do place(database.by_key[key('q', l.id, id)]); end
        -- Anything the order file does not know goes last, by id.
        for _, e in ipairs(database.quests) do
            if (e.log == l.id) then place(e); end
        end
    end
    for _, l in ipairs(logs.missions) do
        for _, e in ipairs(database.missions) do
            if (e.log == l.id) then place(e); end
        end
    end

    local function by_order(a, b) return a.order < b.order; end
    table.sort(database.quests, by_order);
    table.sort(database.missions, by_order);
end

--[[
* Loads the bundled data files and the hand-maintained overrides.
--]]
function database.load()
    local quests    = safe_require('data.quests');
    local missions  = safe_require('data.missions');
    local overrides = safe_require('data.overrides');
    local q_over = overrides.quests or {};
    local m_over = overrides.missions or {};

    database.quests, database.missions, database.by_key = {}, {}, {};

    for _, q in ipairs(quests) do
        local log = logs.quest_by_id[q.log];
        if (log ~= nil) then
            local e = {
                kind     = 'q',
                log      = q.log,
                id       = q.id,
                name     = q.name,
                exp      = q.exp or 'base',
                approx   = q.approx == true,
                npcs     = q.npcs or {},
                log_name = log.name,
            };
            local o = q_over[('%d:%d'):format(q.log, q.id)];
            if (o ~= nil) then
                for k, v in pairs(o) do e[k] = v; end
                if (o.name ~= nil) then e.approx = false; end
            end
            e.search = build_search_text(e);
            database.quests[#database.quests + 1] = e;
            database.by_key[key('q', e.log, e.id)] = e;
        end
    end

    for _, m in ipairs(missions) do
        local log = logs.mission_by_id[m.log];
        if (log ~= nil) then
            local e = {
                kind     = 'm',
                log      = m.log,
                id       = m.id,
                name     = m.name,
                exp      = m.exp or 'base',
                label    = m.label,
                approx   = m.approx == true,
                npcs     = m.npcs or {},
                log_name = log.name,
                log_short = log.short,
            };
            local o = m_over[('%d:%d'):format(m.log, m.id)];
            if (o ~= nil) then
                for k, v in pairs(o) do e[k] = v; end
                if (o.name ~= nil) then e.approx = false; end
            end
            e.search = build_search_text(e) .. ' ' .. log.short:lower();
            database.missions[#database.missions + 1] = e;
            database.by_key[key('m', e.log, e.id)] = e;
        end
    end

    -- Rhapsodies of Vana'diel: story order, numbers and names from data/rov.lua.
    database.rov, database.rov_chapters = {}, {};
    local rov = safe_require('data.rov');
    if (type(rov) == 'table' and type(rov.missions) == 'table') then
        database.rov_chapters = rov.chapters or {};
        for _, r in ipairs(rov.missions) do
            local e = database.by_key[key('m', 13, r.id)];
            if (e ~= nil) then
                if (m_over[('13:%d'):format(r.id)] == nil) then
                    e.name, e.wiki, e.approx = r.name, r.wiki, false;
                    e.label = 'RoV ' .. r.num;
                    e.search = build_search_text(e) .. ' ' .. e.log_short:lower();
                end
                e.rov = r;
                database.rov[#database.rov + 1] = e;
            end
        end
    end

    assign_order();
    return #database.quests, #database.missions;
end

function database.quest(log, id)
    return database.by_key[key('q', log, id)];
end

function database.mission(log, id)
    return database.by_key[key('m', log, id)];
end

-- Splits a query into lower-case words.
local function tokens(query)
    local out = {};
    for w in (query or ''):lower():gmatch('%S+') do
        out[#out + 1] = w;
    end
    return out;
end

local function matches(e, words)
    for _, w in ipairs(words) do
        if (e.search:find(w, 1, true) == nil) then
            return false;
        end
    end
    return true;
end

--[[
* Searches quests and missions.
*
* @param {string} query - Words to match (all must match) against name, log, mission number and NPCs.
* @param {table} opts - { kind = 'all'|'q'|'m', log = <log id or nil>, filter = function(e) -> bool, status_fn = function(e) -> status, status = 'any'|'current'|'complete'|'open', limit = n }
* @return {table, number} Results (up to limit) and the total number of matches.
--]]
function database.search(query, opts)
    opts = opts or {};
    local words = tokens(query);
    local kind = opts.kind or 'all';
    local limit = opts.limit or 200;
    local results = {};

    local function scan(list)
        for _, e in ipairs(list) do
            if ((opts.log == nil or e.log == opts.log) and (opts.filter == nil or opts.filter(e)) and matches(e, words)) then
                local ok = true;
                if (opts.status ~= nil and opts.status ~= 'any' and opts.status_fn ~= nil) then
                    local s = opts.status_fn(e);
                    if (opts.status == 'open') then
                        ok = (s == nil);
                    else
                        ok = (s == opts.status);
                    end
                end
                if (ok) then
                    results[#results + 1] = e;
                end
            end
        end
    end

    if (kind == 'all' or kind == 'q') then scan(database.quests); end
    if (kind == 'all' or kind == 'm') then scan(database.missions); end

    -- Exact and prefix name matches first, then progression order.
    local q = (query or ''):lower();
    local function rank(e)
        local n = e.name:lower();
        if (q ~= '' and n == q) then return 0; end
        if (q ~= '' and n:sub(1, #q) == q) then return 1; end
        return 2;
    end
    table.sort(results, function (a, b)
        local ra, rb = rank(a), rank(b);
        if (ra ~= rb) then return ra < rb; end
        return a.order < b.order;
    end);

    local total = #results;
    for i = total, limit + 1, -1 do
        results[i] = nil;
    end
    return results, total;
end

-- Loose form of a title for matching wiki names ("Rhapsodies of Vanadiel" = "Rhapsodies of Vana'diel").
local function norm(s)
    return (s or ''):lower():gsub('[^%w]', '');
end

--[[
* Finds the entry a wiki link points to: by page title (mission pages are titled
* "Zilart Mission 3") or by the shown name. Prefers the same kind and log.
--]]
function database.find_by_title(titles, prefer)
    local wanted = {};
    for _, t in ipairs(titles) do
        if (t ~= nil and t ~= '') then wanted[norm(t)] = true; end
    end
    local best, best_score = nil, -1;
    for _, list in ipairs({ database.missions, database.quests }) do
        for _, e in ipairs(list) do
            if (wanted[norm(e.name)] or wanted[norm(e.label)] or wanted[norm(e.wiki)]) then
                local score = 0;
                if (prefer ~= nil and e.kind == prefer.kind) then score = score + 1; end
                if (prefer ~= nil and e.kind == prefer.kind and e.log == prefer.log) then score = score + 2; end
                if (wanted[norm(e.label)] or wanted[norm(e.wiki)]) then score = score + 4; end
                if (score > best_score) then best, best_score = e, score; end
            end
        end
    end
    return best;
end

return database;
