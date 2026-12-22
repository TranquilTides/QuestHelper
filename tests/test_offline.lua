--[[
* Offline tests for QuestHelper's packet decoding and search.
* Run from the repository root with LuaJIT (Ashita uses LuaJIT 2.1):
*     luajit tests/test_offline.lua
--]]
package.path = './questhelper/?.lua;' .. package.path;

local questlog = require('lib.questlog');
local database = require('lib.database');

local failures = 0;
local function check(cond, what)
    if (not cond) then
        failures = failures + 1;
        print('FAIL: ' .. what);
    else
        print('ok   ' .. what);
    end
end

-- Little-endian payload builders.
local function le32(v)
    return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256);
end
local function le16(v)
    return string.char(v % 256, math.floor(v / 256) % 256);
end
local function payload(words, port)
    local s = '';
    for i = 1, 8 do s = s .. le32(words[i] or 0); end
    return s .. le16(port) .. le16(0);
end
local function bits(list)
    local words = { 0, 0, 0, 0, 0, 0, 0, 0 };
    for _, id in ipairs(list) do
        local w = math.floor(id / 32) + 1;
        words[w] = words[w] + 2 ^ (id % 32);
    end
    return words;
end

-- Quest bitfields: San d'Oria current quests 0 and 10, completed 1 and 255.
local st = questlog.new_state();
check(questlog.apply(st, payload(bits({ 0, 10 }), 0x0050)) == 0x0050, 'apply San d\'Oria current port');
questlog.apply(st, payload(bits({ 1, 255 }), 0x0090));
check(questlog.quest_status(st, 0, 0) == 'current', 'quest 0:0 current');
check(questlog.quest_status(st, 0, 10) == 'current', 'quest 0:10 current');
check(questlog.quest_status(st, 0, 1) == 'complete', 'quest 0:1 complete');
check(questlog.quest_status(st, 0, 255) == 'complete', 'quest 0:255 complete (top bit)');
check(questlog.quest_status(st, 0, 2) == nil, 'quest 0:2 not started');

-- Aht Urhgan current: quest 5 plus ToAU current mission 3 and WotG 0xFFFF (none).
local w = bits({ 5 });
w[5] = 0xFFFF; w[6] = 3; w[7] = 0xFFFF; w[8] = 0xFFFF;
questlog.apply(st, payload(w, 0x0080));
check(questlog.quest_status(st, 6, 5) == 'current', 'Aht Urhgan quest 6:5 current');
check(st.missions[4].current == 3, 'ToAU current mission from 0x0080 word 5');
check(st.missions[5].current == nil, 'WotG none');

-- Main mission port: Bastok nation, mission 12, CoP 318, ACP 2 / AMK 5 / ASA 1, SoA id 9, RoV id 4.
local main = le32(1) .. le32(12) .. le32(0xFFFF) .. le32(318) .. le32(0)
    .. le16(2 + 5 * 16 + 1 * 256) .. le16(0)
    .. le32(9 * 2 + 0x6E) .. le32(4 + 0x6C)
    .. le16(0xFFFF) .. le16(0);
check(#main == 36, 'main payload is 36 bytes');
questlog.apply(st, main);
check(st.nation == 1, 'nation = Bastok');
check(st.missions[1].current == 12, 'Bastok mission 12 current');
check(st.missions[3].current == nil, 'RoZ none (0xFFFF)');
check(st.missions[6].current == 318, 'CoP 318 current');
check(questlog.mission_status(st, 6, 218) == 'complete', 'CoP 218 complete (progress based)');
check(st.missions[9].current == 2 and st.missions[10].current == 5 and st.missions[11].current == 1, 'ACP/AMK/ASA nibbles');
check(st.missions[12].current == 9, 'SoA id decoded');
check(st.missions[13].current == 4, 'RoV id decoded');

-- Completed nation missions: Bastok (log 1) missions 0..3 done, Zilart 0 and 4 done.
local d = { 0, 0, 0, 0, 0, 0, 0, 0 };
d[3] = 15;           -- log 1 -> words 2,3 (1-based 3,4)
d[7] = 1 + 16;       -- log 3 -> words 6,7 (1-based 7,8)
questlog.apply(st, payload(d, 0x00D0));
check(questlog.mission_status(st, 1, 3) == 'complete', 'Bastok mission 3 complete');
check(questlog.mission_status(st, 3, 4) == 'complete', 'Zilart mission 4 complete');

-- Hex round trip used by the cache.
check(questlog.from_hex(questlog.to_hex(main)) == main, 'hex round trip');

-- Database.
local nq, nm = database.load();
check(nq > 1000 and nm > 400, ('database loaded %d quests, %d missions'):format(nq, nm));
local r = database.search('sentry', { kind = 'q' });
check(#r >= 1 and r[1].name == 'A Sentry\'s Peril', 'search "sentry" finds A Sentry\'s Peril');
r = database.search('promathia 3-2', { kind = 'm' });
check(#r >= 1 and r[1].name == 'A Vessel Without a Captain', 'search by mission number');
r = database.search('glenne', {});
check(#r >= 1, 'search by NPC name');
r = database.search('', { kind = 'q', log = 0, status = 'current', status_fn = function (e) return questlog.quest_status(st, e.log, e.id); end });
check(#r == 2, 'status filter: 2 active San d\'Oria quests');
local m = database.mission(6, 318);
check(m ~= nil and m.label == 'Promathia 3-2', 'mission lookup by log/id');

-- Progression order: every entry has a place, and follow-ups come after what they need.
local seen_order = {};
for _, list in ipairs({ database.quests, database.missions }) do
    for _, e in ipairs(list) do
        if (e.order == nil or seen_order[e.order]) then check(false, 'no unique place for ' .. e.name); break; end
        seen_order[e.order] = true;
    end
end
local listed = require('data.order');
for log, ids in pairs(listed) do
    for _, id in ipairs(ids) do
        if (database.quest(log, id) == nil) then check(false, ('order.lua lists unknown quest %d:%d'):format(log, id)); end
    end
end
local function before(la, a, lb, b, what)
    check(database.quest(la, a).order < database.quest(lb, b).order, 'progression: ' .. what);
end
before(3, 128, 3, 129, 'limit breaks in level order');
before(2, 66, 2, 67, 'The Three Magi before Recollections');
before(2, 67, 2, 68, 'Recollections before The Root of the Problem');
before(3, 27, 3, 124, 'Gobbiebag Part I before Part X');
r = database.search('', { kind = 'q', log = 2, limit = 1000 });
local sorted = true;
for i = 2, #r do if (r[i - 1].order > r[i].order) then sorted = false; end end
check(#r > 80 and sorted and r[1].name == 'Hat in Hand', 'browsing a log lists it in progression order');
r = database.search('gobbiebag', { kind = 'q' });
check(#r == 10 and r[1].id == 27 and r[10].id == 124, 'searching keeps progression order');
for i = 2, #database.rov do
    if (database.rov[i - 1].order > database.rov[i].order) then check(false, 'RoV story order'); break; end
end

-- Expansion tags and filter.
local logs = require('lib.logs');
check(database.mission(6, 318).exp == 'cop', 'CoP mission tagged cop');
check(#database.rov == 94 and database.rov[1].rov.num == '1-1' and database.rov[94].rov.num == '3-35', 'RoV story order loaded (94 missions)');
check(database.mission(13, 60).label == 'RoV 2-8' and database.mission(13, 60).name == 'The Endless Sky' and not database.mission(13, 60).approx, 'RoV numbers from the wiki table');
check(database.mission(13, 68).name == 'Prime Number' and database.mission(13, 70).rov.reward:find('Crimson') ~= nil, 'RoV names corrected');
check(database.search('rov 3-34', { kind = 'm' })[1] == database.mission(13, 224), 'search finds RoV by number');
check(database.quest(6, 5) ~= nil and database.quest(6, 5).exp == 'toau', 'Aht Urhgan quest tagged toau');
for _, l in ipairs(logs.missions) do
    check(logs.expansion_by_key[l.exp] ~= nil, 'mission log ' .. l.key .. ' has a known expansion');
end
local era75 = {};
for _, x in ipairs(logs.expansions) do era75[x.key] = x.era75; end
local all = database.search('', { kind = 'all' , limit = 100000 });
local kept = database.search('', { kind = 'all', limit = 100000, filter = function (e) return era75[e.exp]; end });
check(#kept < #all and #kept > 0, ('75 era filter keeps %d of %d'):format(#kept, #all));
for _, e in ipairs(kept) do
    if (e.exp == 'soa' or e.exp == 'abyssea') then check(false, 'filter let through ' .. e.name); break; end
end
check(logs.expansion_from_wiki('CoP') == 'cop' and logs.expansion_from_wiki('Rise of the Zilart') == 'rotz' and logs.expansion_from_wiki('') == nil, 'wiki expansion mapping');

-- Records of Eminence: 0x111 (active) and 0x112 (completed pages).
local roe = require('lib.roe');
roe.load();
check(#roe.records > 1000 and roe.by_id[12] ~= nil and roe.by_id[12].goal == 200, 'RoE data loaded (' .. #roe.records .. ' records)');
local rs = roe.new_state();
local active = string.rep('\0', 4);
for slot = 0, 63 do
    local v = 0;
    if (slot == 0) then v = 12 + 143 * 4096; end      -- Vanquish Multiple Enemies I, 143/200
    if (slot == 1) then v = 2 + 1 * 4096; end         -- Vanquish 1 Enemy, 1/1
    if (slot == 63) then v = 4008 + 5 * 4096; end     -- timed record
    active = active .. le32(v);
end
roe.apply_active(rs, active);
check(#rs.active == 3 and rs.progress[12] == 143 and rs.active[3].timed, 'RoE 0x111: ids, progress and the timed slot');
local function log_page(page, ids)
    local bytes = {};
    for j = 1, 128 do bytes[j] = 0; end
    for _, id in ipairs(ids) do
        local local_id = id - page * 1024;
        local j = math.floor(local_id / 8) + 1;
        bytes[j] = bytes[j] + 2 ^ (local_id % 8);
    end
    local s = string.rep('\0', 4);
    for j = 1, 128 do s = s .. string.char(bytes[j]); end
    return s .. le16(page) .. le16(0);
end
check(roe.apply_log(rs, log_page(0, { 1, 3, 500 })) == 0 and roe.apply_log(rs, log_page(1, { 1447 })) == 1, 'RoE 0x112: pages applied');
check(rs.complete[1] and rs.complete[3] and rs.complete[500] and rs.complete[1447] and not rs.complete[2], 'RoE 0x112: completion bits');
check(roe.status(rs, 12) == 'current' and roe.status(rs, 1) == 'complete' and roe.status(rs, 4) == 'open', 'RoE status');
local cur = roe.search(rs, { status = 'current' });
check(#cur == 3 and cur[1].id == 12, 'RoE search: in progress, in server order');
local done = roe.search(rs, { status = 'complete', query = 'mog house' });
check(#done == 1 and done[1].id == 500, 'RoE search: completed + text');
local pk = roe.packet(0x10C, 1447);
check(table.concat(pk, ',') == '12,5,0,0,167,5,0,0', 'RoE take packet 0x10C bytes: ' .. table.concat(pk, ','));
check(table.concat(roe.packet(0x10D, 12), ',') == '13,5,0,0,12,0,0,0', 'RoE drop packet 0x10D bytes');
check(roe.can_take(rs, roe.by_id[4]) == true, 'can take an open record');
check(roe.can_take(rs, roe.by_id[1]) == false, 'cannot retake a completed one-off record');
check(roe.can_take(rs, roe.by_id[4008]) == false, 'cannot take a timed record');
local full = roe.new_state();
for i = 1, 30 do full.active[i] = { id = 100 + i, progress = 0 }; full.progress[100 + i] = 0; end
local _, why_full = roe.can_take(full, roe.by_id[4]);
check(why_full ~= nil and why_full:find('30 slots', 1, true) ~= nil, 'cannot take past 30 slots');
local unity = string.rep('\0', 4) .. le32(1965) .. le16(7) .. le16(0);
roe.apply_unity(rs, unity);
check(rs.sparks == 1965 and rs.deeds == 7, 'RoE 0x110: sparks and deeds');
local cur113 = {};
for i = 1, 0xFC do cur113[i] = '\0'; end
local function put(off, bytes) for k = 1, #bytes do cur113[off + k] = bytes:sub(k, k); end end
put(0x74, le32(2000)); put(0xE4, le32(15215)); put(0xF8, le16(3));
roe.apply_currencies(rs, table.concat(cur113));
check(rs.sparks == 2000 and rs.accolades == 15215 and rs.deeds == 3, 'RoE 0x113: sparks, unity accolades, deeds');
check(roe.completed_count(rs) == 4, 'RoE number completed: ' .. roe.completed_count(rs));
check(roe.reward_text(roe.by_id[1]):find('Strip of Meat Jerky x6', 1, true) ~= nil, 'RoE reward text');

-- Updater: manifest, versions, and an install into a scratch folder with a fake download.
local updater = require('lib.updater');
check(updater.compare('1.10.0', '1.9.9') == 1 and updater.compare('1.0', '1.0.0') == 0 and updater.compare('0.9', '1.0') == -1, 'version compare');
local mf = io.open('questhelper/manifest.txt', 'rb'):read('*a');
local m = updater.parse_manifest(mf);
local mainsrc = io.open('questhelper/questhelper.lua', 'rb'):read('*a');
check(m ~= nil and m.version == mainsrc:match("addon%.version%s*=%s*'([^']+)'"), 'manifest version matches questhelper.lua (run tools/make_manifest.py)');
local stale = {};
for _, f in ipairs(m and m.files or {}) do
    local h = io.open('questhelper/' .. f.path, 'rb');
    local size = h and #h:read('*a') or -1;
    if (h) then h:close(); end
    if (size ~= f.size) then stale[#stale + 1] = f.path; end
end
check(#stale == 0, 'manifest sizes match the files (run tools/make_manifest.py): ' .. table.concat(stale, ', '));
check(m.files[#m.files].path == 'questhelper.lua', 'questhelper.lua is installed last');
check(updater.parse_manifest('version 2\nfile ../evil.lua 3\nfile C:/x.lua 3\nfile ok.lua 3') .files[1].path == 'ok.lua', 'manifest rejects paths outside the addon folder');

-- Fake Ashita filesystem and a fake GitHub.
ashita = ashita or {};
ashita.fs = ashita.fs or {};
ashita.fs.create_directory = function (d) os.execute('mkdir -p "' .. d:gsub('\\', '/') .. '"'); end
local scratch = os.tmpname(); os.remove(scratch);
local addon_dir, staging = scratch .. '/addon/', scratch .. '/staging/';
os.execute('mkdir -p "' .. addon_dir .. '"');
local real_open = io.open;
io.open = function (p, mode) return real_open((p:gsub('\\', '/')), mode); end
local remote = { ['manifest.txt'] = 'version 9.0.0\nfile lib/new.lua 5\nfile questhelper.lua 4\n', ['lib/new.lua'] = 'hello', ['questhelper.lua'] = 'main' };
local SHA = string.rep('ab', 20);
local seen = {};
local fake_http = { get = function (host, path, cb)
    seen[#seen + 1] = host .. path;
    if (host == 'api.github.com') then
        return cb(path == '/repos/TranquilTides/QuestHelper/branches/main'
            and { status = 200, body = '{"name":"main","commit":{"sha":"' .. SHA .. '","node_id":"x"}}' } or nil);
    end
    local file = path:match('/questhelper/([^?]+)');
    cb(remote[file] and { status = 200, body = remote[file] } or nil, 'not found');
end };
local result;
updater.check(fake_http, '1.1.0', function (st) result = st; end);
check(result == 'available' and updater.latest.version == '9.0.0', 'update check finds a newer version');
check(updater.ref == SHA and seen[2]:find('/TranquilTides/QuestHelper/' .. SHA .. '/questhelper/manifest.txt', 1, true) ~= nil,
    'update check reads the manifest at the newest commit, not the cached branch');
check(updater.parse_branch('{"message":"API rate limit exceeded"}') == nil, 'a refused API answer falls back to the branch');
local ok_install, info;
updater.install(fake_http, addon_dir, staging, function (ok, i) ok_install, info = ok, i; end);
local got = real_open(addon_dir .. 'lib/new.lua', 'rb');
check(ok_install and got ~= nil and got:read('*a') == 'hello', 'install writes the new files into the addon folder');
check(seen[#seen]:find(SHA, 1, true) ~= nil, 'install downloads files from the same commit');
if (got) then got:close(); end
remote['lib/new.lua'] = 'truncated';
updater.state = 'available';
updater.install(fake_http, addon_dir, staging, function (ok, i) ok_install, info = ok, i; end);
check(ok_install == false and tostring(info):find('expected 5', 1, true) ~= nil, 'a file with the wrong size stops the update');
io.open = real_open;
os.execute('rm -rf "' .. scratch .. '"');

print(failures == 0 and 'ALL PASSED' or (failures .. ' FAILED'));
os.exit(failures == 0 and 0 or 1);
