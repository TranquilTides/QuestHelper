--[[
* Offline tests for wikitext parsing and step detection.
*     luajit tests/test_wiki.lua
* The fixture below is synthetic, written in the same shape as BG Wiki quest pages.
--]]
package.path = './questhelper/?.lua;' .. package.path;

local wiki  = require('lib.wiki');
local steps = require('lib.steps');
local http  = require('lib.http');

local failures = 0;
local function check(cond, what)
    if (not cond) then failures = failures + 1; print('FAIL: ' .. what); else print('ok   ' .. what); end
end

local fixture = table.concat({
    '{{Quest Header',
    '|Start=[[Some Npc]] - [[Southern San d\'Oria]] (F-8)',
    '|Description=Carry a jar to the guard in the forest.',
    '|Fame=S',
    '|Previous=Sample Mission 1-1{{!}}The First One',
    '|Reward={{ItemIcon|Bronze Cap|22}} {{tooltip|text=[[Bronze Cap]]|tooltip=[[File:x.png]]}}',
    '|Image=}}',
    '',
    '==Walkthrough==',
    '*Talk to [[Some Npc]] to receive a {{ItemIcon|Clay Jar|22}} [[Clay Jar]].',
    '*Go to [[West Ronfaure]] and find [[Guard Npc]] at (G-6).',
    '**He is near the \'\'\'gate\'\'\'.',
    '*Trade the jar to him, and he\'ll give back a [[Sealed Letter]].',
    '*Return to Some Npc and trade her the [[Sealed Letter]] to finish.',
    '',
    '== Notes ==',
    'Takes about [https://example.com five minutes].<br/>Easy.',
    '[[Category:Test Quests]]',
}, '\n');

local page = wiki.parse('Sample Quest', fixture);
check(page.fields['Start'] == 'Some Npc - Southern San d\'Oria (F-8)', 'Start field cleaned: ' .. tostring(page.fields['Start']));
check(page.fields['Reward'] == 'Bronze Cap', 'Reward tooltip template -> text: ' .. tostring(page.fields['Reward']));
check(page.fields['Previous'] == 'The First One', 'Previous uses label after {{!}}');
check(page.fields['Image'] == nil, 'empty fields dropped');
check(#page.steps == 4, 'four walkthrough steps: ' .. #page.steps);
check(page.steps[1].text == 'Talk to Some Npc to receive a Clay Jar.', 'step 1 text: ' .. page.steps[1].text);
check(#page.steps[2].sub == 1 and page.steps[2].sub[1] == 'He is near the gate.', 'nested line attached to step 2');
local notes;
for _, s in ipairs(page.sections) do if (s.title == 'Notes') then notes = s; end end
check(notes ~= nil and notes.lines[1].text == 'Takes about five minutes. Easy.', 'notes cleaned');

-- Step detection.
local function owner(set)
    return function (name) return set[name]; end;
end
local cur = steps.detect(page.steps, owner({}));
check(cur == nil, 'nothing owned -> no detection');
cur = steps.detect(page.steps, owner({ ['Clay Jar'] = 'item' }));
check(cur == 2, 'have Clay Jar -> step 2 (got ' .. tostring(cur) .. ')');
cur = steps.detect(page.steps, owner({ ['Sealed Letter'] = 'key item' }));
check(cur == 4, 'have Sealed Letter -> step 4 (got ' .. tostring(cur) .. ')');

-- HTTP helpers.
local res = http.parse_response('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n');
check(res.status == 200 and res.body == 'hello world', 'chunked response decoded');
check(wiki.urlencode("A Sentry's Peril") == 'A%20Sentry%27s%20Peril', 'urlencode');

-- Parser functions, template parameters, {{!}} tables and wikitables.
local fixture2 = table.concat({
    '{{Mission Header',
    '|Reward=',
    '*{{KI}}[[Gate Pass]]',
    '*Unlock [[Next Area]]',
    '}}',
    '== Walkthrough ==',
    '{| class="wikitable"',
    '! style="color: white" | Useful items:',
    '|-',
    '|',
    '*[[Silent Oil]]',
    '|}',
    '<onlyinclude>{{#ifeq:{{{transcludesection|Instructions}}}|Instructions|',
    '{{{!}} style="width: 100%;"',
    '{{!}}- ',
    '{{!}} style="vertical-align: top" {{!}}',
    '\'\'\'Part one\'\'\'',
    '*Talk to [[Someone]].',
    '**Near the door.',
    '*Fight the [[Boss]].',
    '{{!}}}',
    '}}</onlyinclude>',
}, '\n');
local p2 = wiki.parse('Sample Mission', fixture2);
check(p2.fields['Reward'] == 'Gate Pass; Unlock Next Area', 'multi-line field joined: ' .. tostring(p2.fields['Reward']));
check(#p2.steps == 2, 'only the two real bullets are steps (got ' .. #p2.steps .. ')');
check(p2.steps[1].text == 'Talk to Someone.', 'step 1 from inside #ifeq');
local texts = {};
for _, l in ipairs(p2.walkthrough.lines) do texts[#texts + 1] = l.text; end
local joined = table.concat(texts, ' / ');
check(not joined:find('style=', 1, true) and not joined:find('{{', 1, true), 'no table/template markup leaks: ' .. joined);
check(joined:find('Useful items:', 1, true) ~= nil and joined:find('Silent Oil', 1, true) ~= nil, 'wikitable content kept as context');

-- wiki.get with a stub http/json: missing page falls back to search, then loads.
local calls = {};
local stub_http = { requests = {} };
function stub_http.get(host, path, cb)
    calls[#calls + 1] = path;
    if (path:find('list=search', 1, true)) then
        cb({ status = 200, body = 'search' });
    elseif (path:find('Gates%20to%20Paradise', 1, true)) then
        cb({ status = 200, body = 'missing' });
    else
        cb({ status = 200, body = 'page' });
    end
end
local stub_json = { decode = function (b)
    if (b == 'missing') then return { error = { code = 'missingtitle' } }; end
    if (b == 'search') then return { query = { search = { { title = 'Gates of Paradise' } } } }; end
    return { parse = { title = 'Gates of Paradise', wikitext = '==Walkthrough==\n*Do the thing.' } };
end };
local slot = wiki.get({ name = 'Gates to Paradise' }, stub_http, stub_json, false);
check(slot.state == 'ready' and slot.page.title == 'Gates of Paradise', 'missing page -> search -> loaded');
check(#calls == 3, 'three requests (page, search, page)');
check(wiki.get({ name = 'Gates to Paradise' }, stub_http, stub_json, false) == slot, 'second call served from memory');

-- Fallback to FFXIclopedia when BG Wiki has nothing, using its {{Quest}} template.
local hosts = {};
local stub2 = { requests = {} };
function stub2.get(host, path, cb)
    hosts[#hosts + 1] = host;
    if (host == 'www.bg-wiki.com') then
        if (path:find('list=search', 1, true)) then cb({ status = 200, body = 'nohit' }); else cb({ status = 200, body = 'missing' }); end
    else
        cb({ status = 200, body = 'clopedia' });
    end
end
local clopedia_text = table.concat({
    '{{Quest',
    '|startnpc=[[Some Npc]] - [[Port Town]] (F-8)',
    '|requirements=Fame 1',
    '|reward=[[Bronze Cap]]',
    '}}',
    '== Walkthrough ==',
    '[[Image:Spot.JPG|thumb|right]]',
    '*Talk to [[Some Npc]].',
    '*Trade the [[Ointment Case]] back.',
    '{{Quest/Description',
    '|summary=Take the jar to the guard.',
    '}}',
    '[[Category:Quests]][[de:Ein Test]]',
}, '\n');
local stub2_json = { decode = function (b)
    if (b == 'missing') then return { error = { code = 'missingtitle' } }; end
    if (b == 'nohit') then return { query = { search = {} } }; end
    return { parse = { title = 'Fallback Quest', wikitext = clopedia_text } };
end };
local fb = wiki.get({ name = 'Fallback Quest' }, stub2, stub2_json, false);
check(fb.state == 'ready' and fb.source == 'ffxi', 'falls back to FFXIclopedia (state ' .. tostring(fb.state) .. ')');
check(hosts[#hosts] == 'ffxiclopedia.fandom.com', 'last request went to FFXIclopedia');
check(fb.page.fields['Start'] == 'Some Npc - Port Town (F-8)' and fb.page.fields['Quest Reqs'] == 'Fame 1', 'FFXIclopedia field names mapped');
check(fb.page.fields['Description'] == 'Take the jar to the guard.', 'Quest/Description summary used');
check(#fb.page.steps == 2, 'FFXIclopedia walkthrough steps');
local all_text = {};
for _, l in ipairs(fb.page.walkthrough.lines) do all_text[#all_text + 1] = l.text; end
check(not table.concat(all_text, ' '):find('de:', 1, true), 'interlanguage link removed');
check(wiki.page_url('A Sentry\'s Peril', 'ffxi') == 'https://ffxiclopedia.fandom.com/wiki/A_Sentry%27s_Peril', 'FFXIclopedia page url');

-- Data tables: header cells label the data cells, rows that start with "||" and cells that
-- continue on the next lines (shape of BG Wiki's mission boss tables).
local fixture3 = table.concat({
    '== Boss Fight ==',
    '*Enter the BCNM.',
    '{{{!}} class="wikitable missions" {{!}}',
    '{{!}}-',
    '! style="background:#9d5353" {{!}} Area !! style="color: white" {{!}}Boss !! Abilities !! style="x" {{!}} Notes',
    '{{!}}-',
    '{{!}}{{!}} [[Some Chamber]] {{!}}{{!}} [[Boss A]] (THF), [[Boss B]] (BLM) {{!}}{{!}}',
    '*[[Boss A]]:',
    '**Uses [[Perfect Dodge]].',
    '{{!}}{{!}}',
    '*Kill Boss A first.',
    '{{!}}}',
}, '\n');
local p3 = wiki.parse('Boss Mission', fixture3);
local boss = nil;
for _, sec in ipairs(p3.sections) do if (sec.title == 'Boss Fight') then boss = sec; end end
local texts = {};
for _, l in ipairs(boss and boss.lines or {}) do texts[#texts + 1] = l.text; end
local joined = table.concat(texts, ' / ');
check(joined:find('Area: Some Chamber', 1, true) ~= nil, 'row starting with || maps to its header: ' .. joined);
check(joined:find('Boss: Boss A (THF), Boss B (BLM)', 1, true) ~= nil, 'second cell gets its header');
check(joined:find('|', 1, true) == nil, 'no stray pipes');
check(texts[2] ~= 'Area' and joined:find('Area / Boss', 1, true) == nil, 'header cells are not shown on their own');
check(joined:find('Abilities / Boss A:', 1, true) ~= nil, 'continued cell is labelled with its header');
check(joined:find('Notes / Kill Boss A first.', 1, true) ~= nil, 'cell started by a bare || is labelled');

-- Step locations: zone from links or text, map number, grid square, NPC zone, carried forward.
local location = require('lib.location');
location.set_zones({ 'Temple of Uggalepih', 'Yhoator Jungle', 'Den of Rancor', 'Norg', 'Southern San d\'Oria' });
check(location.grid('Head to the door at (J-6).').label == 'J-6', 'grid (J-6)');
check(location.grid('Enter at (J-11/12).').label == 'J-11', 'grid (J-11/12)');
check(location.grid('Head to (D/E-5) on map 1.').label == 'D-5', 'grid (D/E-5)');
check(location.grid('Rhapsodies Mission 2-24 (Check below)') == nil, 'no grid in mission numbers or words');
check(location.map_number('on Map 3 (J-6)') == 3, 'map number');
local locpage = wiki.parse('Loc', table.concat({
    '==Walkthrough==',
    '*Head to [[Temple of Uggalepih]] in [[Yhoator Jungle]] (J-11) and enter.',
    '*Navigate to the Granite Door on Map 3 (J-6).',
    '*Talk to [[Some Npc]].',
    '*Return to Norg for a cutscene.',
}, '\n'));
local locs = location.for_page(locpage, { npcs = { { name = 'Some Npc', zone = 230 } } });
check(locs[1].zone == 'Temple of Uggalepih' and locs[1].grid.label == 'J-11', 'step 1: zone from the first linked zone, J-11');
check(locs[2].zone == 'Temple of Uggalepih' and locs[2].zone_from == 'earlier' and locs[2].map == 3, 'step 2: zone carried forward, map 3');
check(locs[3].npc == 'Some Npc', 'step 3: NPC from server data');
check(locs[4].zone == 'Norg' and locs[4].zone_from == 'step', 'step 4: zone named in plain text');

-- Places from NPC and monster pages, and steps resolved with them.
local npc_place = wiki.parse_place('{{NPC\n|Name={{PAGENAME}}\n|Type=Quest NPC\n|Location=[[Kazham]]\n|Position=J-9\n|Description=\n}}\n====Starts Quests====');
check(npc_place.kind == 'npc' and npc_place.zone == 'Kazham' and npc_place.position == 'J-9', 'NPC page: Location and Position');
local mob_place = wiki.parse_place('{{Adversary Description\n|Notes=\n* At (I-10)\n}}\n{{Adversary Table\n|Adversary Row=\n{{Adversary Row\n|Zone= Temple of Uggalepih\n|Level= 65\n}}\n}}');
check(mob_place.kind == 'mob' and mob_place.zone == 'Temple of Uggalepih', 'monster page: zone from the first Adversary Row');
check(wiki.parse_place('An item page.').zone == nil, 'other pages: no place');

location.set_zones({ 'Kazham', 'Norg', 'Temple of Uggalepih' });
local rp = wiki.parse('Resolve', table.concat({
    '==Walkthrough==',
    '*Talk to [[Gilgamesh]] in [[Norg]].',
    '*Then talk to [[Jakoh Wahcondalo]] with your [[Some Item]].',
    '*Defeat the [[Temple Guardian]] at (I-10).',
}, '\n'));
local places = {
    ['Jakoh Wahcondalo'] = { state = 'ready', kind = 'npc', zone = 'Kazham', position = 'J-9' },
    ['Some Item'] = { state = 'ready' },
    ['Temple Guardian'] = { state = 'loading' },
    ['Gilgamesh'] = { state = 'ready', kind = 'npc', zone = 'Norg', position = 'Map 2 (G-8)' },
};
local asked = {};
local function place_fn(t) asked[#asked + 1] = t; return places[t] or { state = 'ready' }; end
local l1 = location.resolve(rp, nil, 1, place_fn);
check(l1.zone == 'Norg' and l1.zone_from == 'wiki' and l1.grid.label == 'G-8' and l1.map == 2, 'step 1: NPC page gives zone, map 2 and G-8');
local l2 = location.resolve(rp, nil, 2, place_fn);
check(l2.zone == 'Kazham' and l2.grid.label == 'J-9' and l2.npc == 'Jakoh Wahcondalo', 'step 2: NPC page beats the carried-forward zone');
local l3, pending3 = location.resolve(rp, nil, 3, place_fn);
check(pending3 and l3.grid.label == 'I-10', 'step 3: still looking up, text grid shown meanwhile');
check(rp.resolved[3] == nil, 'pending lookups are not cached');
places['Temple Guardian'] = { state = 'ready', kind = 'mob', zone = 'Temple of Uggalepih' };
local l3b, pending3b = location.resolve(rp, nil, 3, place_fn);
check(not pending3b and l3b.zone == 'Temple of Uggalepih' and l3b.grid.label == 'I-10', 'step 3: monster page zone, step grid kept');
local n = #asked;
location.resolve(rp, nil, 3, place_fn);
check(#asked == n, 'resolved steps are cached');

-- Previous / next links for the chain buttons.
check(page.chain.Previous ~= nil and page.chain.Previous.title == 'Sample Mission 1-1' and page.chain.Previous.label == 'The First One',
    'chain: Previous keeps the page title and the shown name');
check(page.chain.Next == nil, 'chain: no Next when the header has none');
local nonep = wiki.parse('X', '{{Quest Header\n|Previous=None\n|Next=[[Other Quest]]\n}}');
check(nonep.chain.Previous == nil and nonep.chain.Next.title == 'Other Quest', 'chain: "None" ignored, plain link kept');
local database = require('lib.database');
database.load();
local z3 = database.find_by_title({ 'Zilart Mission 3', "Kazham's Chieftainess" }, nil);
check(z3 ~= nil and z3.kind == 'm', 'chain target found by mission page title: ' .. tostring(z3 and z3.name));
local rv = database.find_by_title({ 'Rhapsodies of Vanadiel Mission 2-24', 'The Cursed Temple' }, nil);
check(rv ~= nil and rv.name == 'The Cursed Temple', 'chain target matches without the apostrophe');

print(failures == 0 and 'ALL PASSED' or (failures .. ' FAILED'));
os.exit(failures == 0 and 0 or 1);
