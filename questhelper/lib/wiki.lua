--[[
* QuestHelper - BG Wiki pages for quests and missions.
*
* Fetches a page's wikitext through the MediaWiki API (action=parse), caches it on
* disk, and turns it into plain text the window can show:
*   - header fields from {{Quest Header}} / {{Mission Header}} (start NPC, requirements, reward...)
*   - sections (Walkthrough, Notes, ...) as lists of lines with indent levels
*   - link targets per walkthrough step, used to detect progress from key items and items
*
* Wiki text is fetched on demand on the player's machine and is not bundled with the addon.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local wiki = {
    pages     = {},   -- [cache key] = { state = 'loading'|'ready'|'error', page = parsed, error = msg }
    cache_dir = nil,
};

-------------------------------------------------------------------------------
-- Wikitext parsing (pure Lua, testable offline).
-------------------------------------------------------------------------------

-- Splits a template body on top-level '|' (ignores pipes inside [[ ]] and {{ }}).
local function split_params(body)
    local parts, depth_b, depth_t, start = {}, 0, 0, 1;
    local i = 1;
    while i <= #body do
        local two = body:sub(i, i + 1);
        if (two == '[[') then depth_b = depth_b + 1; i = i + 2;
        elseif (two == ']]') then depth_b = math.max(0, depth_b - 1); i = i + 2;
        elseif (two == '{{') then depth_t = depth_t + 1; i = i + 2;
        elseif (two == '}}') then depth_t = math.max(0, depth_t - 1); i = i + 2;
        else
            if (body:sub(i, i) == '|' and depth_b == 0 and depth_t == 0) then
                parts[#parts + 1] = body:sub(start, i - 1);
                start = i + 1;
            end
            i = i + 1;
        end
    end
    parts[#parts + 1] = body:sub(start);
    return parts;
end
wiki.split_params = split_params;

-- Finds the matching '}}' for a '{{' at position i. Returns the end index.
local function match_template(text, i)
    local depth = 0;
    local j = i;
    while j <= #text do
        local two = text:sub(j, j + 1);
        if (two == '{{') then depth = depth + 1; j = j + 2;
        elseif (two == '}}') then
            depth = depth - 1;
            if (depth == 0) then return j + 1; end
            j = j + 2;
        else
            j = j + 1;
        end
    end
    return nil;
end

-- Templates whose first positional argument is the visible text.
local KEEP_FIRST = { ['color'] = 2, ['colour'] = 2, ['nowrap'] = 1, ['tt'] = 1 };

--[[
* Converts a fragment of wikitext to plain text.
* Also returns the list of wiki link targets it contained.
--]]
local function clean(text, links)
    links = links or {};
    if (text == nil) then return '', links; end

    -- Templates, innermost first by repeated passes.
    local out = {};
    local i = 1;
    while i <= #text do
        local s = text:find('{{', i, true);
        if (s == nil) then
            out[#out + 1] = text:sub(i);
            break;
        end
        out[#out + 1] = text:sub(i, s - 1);
        local e = match_template(text, s);
        if (e == nil) then
            out[#out + 1] = text:sub(s);
            break;
        end
        local inner = text:sub(s + 2, e - 2);
        local params = split_params(inner);
        local name = (params[1] or ''):gsub('^%s+', ''):gsub('%s+$', ''):lower();
        if (name == '!') then
            out[#out + 1] = '|';
        elseif (name == 'tooltip') then
            for _, p in ipairs(params) do
                local v = p:match('^%s*text%s*=(.*)$');
                if (v ~= nil) then out[#out + 1] = (clean(v, links)); end
            end
        elseif (KEEP_FIRST[name] ~= nil and params[KEEP_FIRST[name] + 1] ~= nil) then
            out[#out + 1] = (clean(params[KEEP_FIRST[name] + 1], links));
        elseif (name == 'ki' or name == 'keyitem' or name == 'key item') then
            local v = params[2] or '';
            links[#links + 1] = v;
            out[#out + 1] = v;
        end
        -- Every other template (icons, boxes, references) is dropped.
        i = e + 1;
    end
    text = table.concat(out);

    -- Files and categories.
    text = text:gsub('%[%[%s*[Ff]ile:[^%]]-%]%]', '');
    text = text:gsub('%[%[%s*[Ii]mage:[^%]]-%]%]', '');
    text = text:gsub('%[%[%s*[Cc]ategory:[^%]]-%]%]', '');
    text = text:gsub('%[%[%a%a%a?:[^%]]-%]%]', '');  -- interlanguage links like [[de:...]]

    -- Internal links.
    text = text:gsub('%[%[([^%]|]+)|([^%]]+)%]%]', function (target, label)
        links[#links + 1] = target;
        return label;
    end);
    text = text:gsub('%[%[([^%]]+)%]%]', function (target)
        links[#links + 1] = target;
        return target;
    end);

    -- External links [http://x label].
    text = text:gsub('%[https?://%S+%s+([^%]]+)%]', '%1');
    text = text:gsub('%[https?://%S+%]', '');

    -- Formatting and html.
    text = text:gsub("'''''", ''):gsub("'''", ''):gsub("''", '');
    text = text:gsub('<[Bb][Rr]%s*/?>', ' ');
    text = text:gsub('<ref[^>]*/>', ''):gsub('<ref.-</ref>', '');
    text = text:gsub('<[^>]+>', '');
    text = text:gsub('&nbsp;', ' '):gsub('&amp;', '&'):gsub('&lt;', '<'):gsub('&gt;', '>'):gsub('&quot;', '"');
    text = text:gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '');
    return text, links;
end
wiki.clean = clean;

--[[
* Whole-page cleanup before line parsing:
*   - template parameters {{{name|default}}} become their default
*   - parser functions #if / #ifeq / #switch are evaluated, others dropped
*   - {{!}} becomes |, <onlyinclude>/<noinclude>/<includeonly> tags are removed
*   - HTML comments are removed
--]]
local function trim(v) return (v:gsub('^%s+', ''):gsub('%s+$', '')); end

local function eval_parser_function(inner)
    local params = split_params(inner);
    local head = params[1] or '';
    local fname, first = head:match('^%s*#(%w+)%s*:(.*)$');
    if (fname == nil) then return nil; end
    fname = fname:lower();
    if (fname == 'ifeq') then
        if (trim(first) == trim(params[2] or '')) then
            return params[3] or '';
        end
        return params[4] or '';
    elseif (fname == 'if') then
        if (trim(first) ~= '') then return params[2] or ''; end
        return params[3] or '';
    elseif (fname == 'switch') then
        local key = trim(first);
        local default = '';
        for idx = 2, #params do
            local k, v = params[idx]:match('^([^=]*)=(.*)$');
            if (k ~= nil) then
                if (trim(k) == key) then return v; end
                if (trim(k) == '#default') then default = v; end
            else
                default = params[idx];
            end
        end
        return default;
    end
    return '';
end

function wiki.preprocess(text)
    text = text:gsub('<!%-%-.-%-%->', '');
    text = text:gsub('</?onlyinclude>', ''):gsub('</?noinclude>', ''):gsub('</?includeonly>', '');

    -- {{{param|default}}} -> default, innermost first.
    for _ = 1, 10 do
        local before = text;
        text = text:gsub('{{{([^{}|]*)|([^{}]*)}}}', '%2');
        text = text:gsub('{{{[^{}|]*}}}', '');
        if (text == before) then break; end
    end

    -- Parser functions, innermost-first by rescanning until nothing changes.
    for _ = 1, 20 do
        local changed = false;
        local out, i = {}, 1;
        while true do
            local s = text:find('{{%s*#', i);
            if (s == nil) then out[#out + 1] = text:sub(i); break; end
            local e = match_template(text, s);
            if (e == nil) then out[#out + 1] = text:sub(i); break; end
            out[#out + 1] = text:sub(i, s - 1);
            local result = eval_parser_function(text:sub(s + 2, e - 2));
            out[#out + 1] = result or text:sub(s, e);
            if (result ~= nil) then changed = true; end
            i = e + 1;
        end
        text = table.concat(out);
        if (not changed) then break; end
    end

    text = text:gsub('{{!}}', '|');
    return text;
end

-- Header fields shown in the details pane, in this order.
wiki.HEADER_FIELDS = {
    { 'Start',       'Start' },
    { 'Description', 'Description' },
    { 'Fame',        'Fame' },
    { 'FLevel',      'Fame level' },
    { 'Quest Reqs',  'Requires' },
    { 'Item Reqs',   'Items needed' },
    { 'Level',       'Level' },
    { 'Repeatable',  'Repeatable' },
    { 'Previous',    'Previous' },
    { 'Next',        'Next' },
    { 'Title',       'Title' },
    { 'Reward',      'Reward' },
};

-- Templates that hold page header fields (lower case).
wiki.HEADER_TEMPLATES = {
    ['quest header'] = true, ['mission header'] = true,
    ['quest'] = true, ['mission'] = true,
    ['quest/description'] = true, ['mission/description'] = true,
};

-- Field names used by the different wikis -> the names in HEADER_FIELDS (lower-case keys).
wiki.FIELD_ALIASES = {
    ['start'] = 'Start', ['startnpc'] = 'Start', ['start npc'] = 'Start',
    ['description'] = 'Description', ['summary'] = 'Description',
    ['fame'] = 'Fame', ['flevel'] = 'FLevel',
    ['quest reqs'] = 'Quest Reqs', ['requirements'] = 'Quest Reqs', ['requirement'] = 'Quest Reqs',
    ['item reqs'] = 'Item Reqs', ['items'] = 'Item Reqs',
    ['level'] = 'Level', ['repeatable'] = 'Repeatable',
    ['previous'] = 'Previous', ['next'] = 'Next',
    ['title'] = 'Title', ['reward'] = 'Reward', ['rewards'] = 'Reward',
    ['expansion'] = 'Expansion',
};

--[[
* Parses page wikitext.
*
* @return {table} { title, fields = { [name] = text }, sections = { { title, lines = { { text, depth, links } } } }, steps = <walkthrough lines> }
--]]
function wiki.parse(title, wikitext)
    local page = { title = title, fields = {}, sections = {}, steps = {}, chain = {} };
    local text = wikitext or '';

    -- Header templates: BG Wiki {{Quest Header}} / {{Mission Header}},
    -- FFXIclopedia {{Quest}} / {{Mission}} and {{Quest/Description}}.
    local out, i = {}, 1;
    while true do
        local hs = text:find('{{', i, true);
        if (hs == nil) then out[#out + 1] = text:sub(i); break; end
        local he = match_template(text, hs);
        if (he == nil) then out[#out + 1] = text:sub(i); break; end
        local name = text:sub(hs + 2, he - 2):match('^%s*([^|}\n]-)%s*[|\n}]') or '';
        if (wiki.HEADER_TEMPLATES[name:lower()]) then
            out[#out + 1] = text:sub(i, hs - 1);
            local params = split_params(text:sub(hs + 2, he - 2));
            for idx = 2, #params do
                local k, v = params[idx]:match('^%s*([^=]-)%s*=(.*)$');
                if (k ~= nil) then
                    k = wiki.FIELD_ALIASES[k:lower()] or k;
                    -- Multi-line bullet values ("\n*A\n*B") become "A; B".
                    v = v:gsub('^%s*[%*#]+%s*', ''):gsub('\n%s*[%*#]+%s*', '; ');
                    local value = (clean(v));
                    if (k == 'Previous' or k == 'Next') then
                        -- 'Promathia Mission 1-1|The Rites of Life' -> 'The Rites of Life'
                        local target = value:match('^%s*(.-)%s*|') or value;
                        value = value:match('|%s*(.-)%s*$') or value;
                        -- Several (";"-separated): the first one is the link offered.
                        target = target:match('^([^;]+)') or target;
                        local label = value:match('^([^;]+)') or value;
                        local low = label:lower():gsub('%s', '');
                        if (low ~= '' and low ~= 'none' and low ~= 'n/a' and low ~= '-' and page.chain[k] == nil) then
                            page.chain[k] = { title = target:gsub('%s+$', ''), label = label:gsub('%s+$', '') };
                        end
                    end
                    if (value ~= '' and page.fields[k] == nil) then
                        page.fields[k] = value;
                    end
                end
            end
            -- A header template at the end of the page (FFXIclopedia's description) is
            -- removed along with the text around it, so keep everything else.
        else
            out[#out + 1] = text:sub(i, he);
        end
        i = he + 1;
    end
    text = table.concat(out);

    text = wiki.preprocess(text);

    -- Sections and lines.
    local current = { title = 'Overview', lines = {} };
    page.sections[1] = current;
    -- Stack of open tables; content inside a "wikitable" (item lists, data tables) is
    -- context, never a walkthrough step. Layout-only tables are ignored.
    -- Each open table remembers its header cells and the current column, so data cells
    -- read "Header: value" and a cell continued on the following lines gets its header
    -- as a label.
    local tables = {};
    local function in_wikitable()
        for _, t in ipairs(tables) do
            if (t.wt) then return true; end
        end
        return false;
    end
    local function add_line(raw, depth, is_list, unboxed)
        local links = {};
        local plain = (clean(raw, links));
        if (plain ~= '') then
            local boxed = not unboxed and in_wikitable();
            current.lines[#current.lines + 1] = {
                text = plain,
                depth = boxed and math.max(depth, 1) or depth,
                links = links,
                list = is_list and not boxed,
                cell = unboxed or nil,   -- a table cell shown as "Header: value" or a label
                label = unboxed == 'label' or nil,
            };
        end
    end
    -- Splits a table line into cell contents (attributes removed).
    local function cells_of(body)
        local out = {};
        for cell in (body .. '||'):gmatch('(.-)||') do
            local content = cell;
            local params = split_params(cell);
            if (#params >= 2 and (params[1]:find('=') or params[1]:match('^%s*$'))) then
                content = table.concat(params, '|', 2);
            end
            -- A cell that is only HTML attributes (style="..." class="...") has no content.
            if (content:gsub('[%w%-]+%s*=%s*"[^"]*"', ''):gsub('[%s|]', '') == '') then
                content = '';
            end
            out[#out + 1] = content;
        end
        return out;
    end
    for line in (text .. '\n'):gmatch('([^\n]*)\n') do
        local heading = line:match('^%s*==+%s*(.-)%s*==+%s*$');
        local trimmed = line:gsub('^%s+', '');
        local tbl = tables[#tables];
        if (heading ~= nil) then
            current = { title = (clean(heading)), lines = {} };
            page.sections[#page.sections + 1] = current;
        elseif (trimmed:find('^{|')) then
            tables[#tables + 1] = { wt = trimmed:find('wikitable', 1, true) ~= nil, headers = {}, col = 0 };
        elseif (trimmed:find('^|}')) then
            tables[#tables] = nil;
        elseif (trimmed:find('^|%-')) then
            if (tbl) then tbl.col = 0; end            -- new row
        elseif (trimmed:find('^|%+')) then
            add_line(trimmed:sub(3), 0, false);       -- table caption
        elseif (trimmed:find('^!')) then
            -- Header cells: "! a !! b". Remembered, not shown.
            local cells = cells_of(trimmed:sub(2):gsub('!!', '||'));
            for _, c in ipairs(cells) do
                if (tbl) then
                    tbl.col = tbl.col + 1;
                    tbl.headers[tbl.col] = (clean(c));
                else
                    add_line(c, 0, false);
                end
            end
        elseif (trimmed:find('^|')) then
            -- Data cells: "| a || b", each optionally "attributes | content".
            local cells = cells_of(trimmed:sub(2));
            for idx, c in ipairs(cells) do
                if (tbl) then tbl.col = tbl.col + 1; end
                local head = tbl and tbl.headers[tbl.col];
                if (head == '') then head = nil; end
                if (c:match('%S')) then
                    if (head) then
                        add_line(head .. ': ' .. c, 0, false, true);
                    else
                        add_line(c, 0, false);
                    end
                elseif (idx == #cells and head) then
                    -- The cell continues on the next lines: label it.
                    add_line(head, 0, false, 'label');
                end
            end
        else
            local markers, rest = line:match('^([%*#:;]+)%s*(.*)$');
            local depth, is_list = 0, false;
            if (markers ~= nil) then
                depth = #markers;
                is_list = markers:find('[%*#]') ~= nil;
                line = rest;
            end
            add_line(line, depth, is_list);
        end
    end

    -- Drop empty sections.
    local kept = {};
    for _, sec in ipairs(page.sections) do
        if (#sec.lines > 0) then kept[#kept + 1] = sec; end
    end
    page.sections = kept;

    -- Walkthrough steps. When the walkthrough has bullet lists, each top-level bullet is
    -- a step and everything else (headings, paragraphs, nested bullets) is context.
    -- Without bullets, each paragraph is a step.
    for _, sec in ipairs(page.sections) do
        local t = sec.title:lower();
        if (t:find('walkthrough', 1, true) or t == 'steps' or t:find('instructions', 1, true)) then
            sec.is_walkthrough = true;
            local has_list = false;
            for _, l in ipairs(sec.lines) do
                if (l.list and l.depth == 1) then has_list = true; break; end
            end
            for _, l in ipairs(sec.lines) do
                local is_step = (has_list and l.list and l.depth == 1) or (not has_list and l.depth == 0 and not l.cell);
                if (is_step) then
                    page.steps[#page.steps + 1] = { text = l.text, links = l.links, sub = {} };
                    l.step = #page.steps;
                elseif (#page.steps > 0 and l.depth > 0) then
                    local parent = page.steps[#page.steps];
                    parent.sub[#parent.sub + 1] = l.text;
                    for _, lk in ipairs(l.links) do parent.links[#parent.links + 1] = lk; end
                end
            end
            page.walkthrough = sec;
            break;
        end
    end

    return page;
end

-------------------------------------------------------------------------------
-- Fetching and caching (needs Ashita at runtime).
-------------------------------------------------------------------------------

local function urlencode(s)
    return (s:gsub('[^%w%-%._~]', function (c) return ('%%%02X'):format(c:byte()); end));
end
wiki.urlencode = urlencode;

-- Wikis to try, in order. Both are MediaWiki sites with the same API.
wiki.sources = {
    { key = 'bg',   name = 'BG Wiki',      host = 'www.bg-wiki.com',          page_prefix = '/ffxi/' },
    { key = 'ffxi', name = 'FFXIclopedia', host = 'ffxiclopedia.fandom.com',  page_prefix = '/wiki/' },
};
wiki.source_by_key = {};
for _, src in ipairs(wiki.sources) do wiki.source_by_key[src.key] = src; end

function wiki.api_path(title)
    return '/api.php?action=parse&prop=wikitext&format=json&formatversion=2&redirects=1&page=' .. urlencode(title);
end

function wiki.search_path(query)
    return '/api.php?action=query&list=search&format=json&formatversion=2&srlimit=1&srsearch=' .. urlencode(query);
end

function wiki.page_url(title, source_key)
    local src = wiki.source_by_key[source_key or 'bg'] or wiki.sources[1];
    return ('https://%s%s%s'):format(src.host, src.page_prefix, urlencode((title:gsub(' ', '_'))):gsub('%%2F', '/'));
end

-- Title to request for a database entry.
function wiki.title_for(e)
    return e.wiki or e.name;
end

-- True when a parsed page has something worth showing.
function wiki.has_content(page)
    if (page == nil) then return false; end
    if (#page.steps > 0) then return true; end
    for _ in pairs(page.fields) do return true; end
    return false;
end

local function cache_file(title)
    if (wiki.cache_dir == nil) then return nil; end
    local safe = title:gsub('[^%w%-_ ]', '_');
    return wiki.cache_dir .. safe .. '.lua';
end

local function cache_read(title)
    local f = cache_file(title);
    if (f == nil) then return nil; end
    local ok, data = pcall(function () return dofile(f); end);
    if (ok and type(data) == 'table' and type(data.wikitext) == 'string') then
        return data;
    end
    return nil;
end

local function cache_write(title, resolved, wikitext, source_key)
    local f = cache_file(title);
    if (f == nil) then return; end
    local h = io.open(f, 'w');
    if (h == nil) then return; end
    h:write(('return { title = %q, source = %q, fetched = %d, wikitext = %q };\n'):format(
        resolved, source_key, os.time(), wikitext));
    h:close();
end

function wiki.init(install_path, addon_name)
    wiki.cache_dir = ('%s\\config\\addons\\%s\\wiki\\'):format(install_path, addon_name);
    pcall(function () ashita.fs.create_directory(wiki.cache_dir); end);
end

--[[
* Returns the page state for a database entry, starting a fetch if needed.
*
* Tries BG Wiki first (page, then a search for the title); if that finds nothing
* useful, tries FFXIclopedia the same way.
*
* @return {table} { state = 'queued'|'loading'|'ready'|'error', page, source, error }
--]]
function wiki.get(e, http, json, refresh)
    local title = wiki.title_for(e);
    local slot = wiki.pages[title];
    if (slot ~= nil and not refresh) then
        return slot;
    end

    if (not refresh) then
        local cached = cache_read(title);
        if (cached ~= nil) then
            slot = {
                state   = 'ready',
                page    = wiki.parse(cached.title, cached.wikitext),
                source  = cached.source or 'bg',
                fetched = cached.fetched,
            };
            wiki.pages[title] = slot;
            return slot;
        end
    end

    -- Keep at most two requests in flight; callers simply ask again next frame.
    if (#http.requests >= 2) then
        return { state = 'queued' };
    end

    slot = { state = 'loading', tried = {} };
    wiki.pages[title] = slot;

    local function decode(res)
        if (res == nil or res.status ~= 200) then
            return nil, ('HTTP %s'):format(res and tostring(res.status) or '?');
        end
        local ok, data = pcall(json.decode, res.body);
        if (not ok or type(data) ~= 'table') then
            return nil, 'could not read the wiki response';
        end
        return data;
    end

    local try_source;

    local function next_source(index, why)
        slot.tried[#slot.tried + 1] = ('%s: %s'):format(wiki.sources[index].name, why);
        if (index < #wiki.sources) then
            return try_source(index + 1);
        end
        slot.state = 'error';
        slot.error = 'not found on any wiki (' .. table.concat(slot.tried, '; ') .. ')';
    end

    local function fetch_page(index, page_title, allow_search)
        local src = wiki.sources[index];
        http.get(src.host, wiki.api_path(page_title), function (res, err)
            if (res == nil) then return next_source(index, err); end
            local data, derr = decode(res);
            if (data == nil) then return next_source(index, derr); end

            if (data.parse ~= nil and type(data.parse.wikitext) == 'string') then
                local resolved = data.parse.title or page_title;
                local page = wiki.parse(resolved, data.parse.wikitext);
                if (wiki.has_content(page)) then
                    cache_write(title, resolved, data.parse.wikitext, src.key);
                    slot.page = page;
                    slot.source = src.key;
                    slot.fetched = os.time();
                    slot.state = 'ready';
                    return;
                end
                return next_source(index, 'page has no quest details');
            end

            if (not allow_search) then
                return next_source(index, 'page not found');
            end
            -- Not found: names generated from IDs may lack punctuation, so search.
            http.get(src.host, wiki.search_path(page_title), function (sres, serr)
                if (sres == nil) then return next_source(index, serr); end
                local sdata, sderr = decode(sres);
                if (sdata == nil) then return next_source(index, sderr); end
                local hit = sdata.query and sdata.query.search and sdata.query.search[1];
                if (hit == nil or hit.title == nil) then
                    return next_source(index, 'no matching page');
                end
                fetch_page(index, hit.title, false);
            end);
        end);
    end

    try_source = function (index)
        fetch_page(index, title, true);
    end

    try_source(1);
    return slot;
end

-------------------------------------------------------------------------------
-- Places: where an NPC or a monster is, from its own wiki page.
--   BG Wiki NPC pages:     {{NPC |Location=Kazham |Position=J-9 }}
--   BG Wiki monster pages: {{Adversary Row |Zone=Temple of Uggalepih }} (first listing)
-------------------------------------------------------------------------------
wiki.places = {};

local function first_value(v)
    if (v == nil) then return nil; end
    v = v:gsub('<[Bb][Rr]%s*/?>', '\n');
    local first = v:match('^%s*[%*#]*%s*([^\n;]+)') or v;
    local out = (clean(first)):gsub('^%s+', ''):gsub('%s+$', '');
    if (out == '') then return nil; end
    return out;
end

function wiki.parse_place(wikitext)
    local text = wiki.preprocess(wikitext or '');
    local place = {};
    local i = 1;
    while true do
        local hs = text:find('{{', i, true);
        if (hs == nil) then break; end
        local he = match_template(text, hs);
        if (he == nil) then break; end
        local inner = text:sub(hs + 2, he - 2);
        local name = (inner:match('^%s*([^|}\n]-)%s*[|\n}]') or inner):lower();
        local fields = {};
        local params = split_params(inner);
        for idx = 2, #params do
            local k, v = params[idx]:match('^%s*([^=]-)%s*=(.*)$');
            if (k ~= nil) then fields[k:lower()] = v; end
        end
        if (name == 'npc' and place.zone == nil) then
            place.kind = 'npc';
            place.zone = first_value(fields['location'] or fields['zone']);
            place.position = first_value(fields['position'] or fields['coordinates']);
        elseif ((name == 'adversary row' or name == 'mob') and place.zone == nil) then
            place.kind = 'mob';
            place.zone = first_value(fields['zone'] or fields['location']);
            place.position = first_value(fields['position']);
        end
        -- Adversary tables nest rows inside their own template: look inside it too.
        if (name == 'adversary table') then
            i = hs + 2;
        else
            i = he + 1;
        end
    end
    return place;
end

--[[
* Where a linked page (NPC, monster) is, starting a fetch if needed.
*
* @return {table} { state = 'queued'|'loading'|'ready', zone, position, kind }
--]]
function wiki.place(title, http, json)
    local slot = wiki.places[title];
    if (slot ~= nil) then return slot; end

    local key = 'place ' .. title;
    local cached = cache_read(key);
    if (cached ~= nil) then
        slot = wiki.parse_place(cached.wikitext);
        slot.state = 'ready';
        wiki.places[title] = slot;
        return slot;
    end
    if (http == nil or json == nil) then return { state = 'ready' }; end
    if (#http.requests >= 2) then return { state = 'queued' }; end

    slot = { state = 'loading' };
    wiki.places[title] = slot;
    local src = wiki.sources[1];
    http.get(src.host, wiki.api_path(title), function (res)
        local wikitext = '';
        if (res ~= nil and res.status == 200) then
            local ok, data = pcall(json.decode, res.body);
            if (ok and type(data) == 'table' and data.parse ~= nil and type(data.parse.wikitext) == 'string') then
                wikitext = data.parse.wikitext;
            end
        elseif (res == nil) then
            -- Network trouble: nothing for now (not cached, so a reload tries again).
            slot.state = 'ready';
            return;
        end
        cache_write(key, title, wikitext, src.key);
        local place = wiki.parse_place(wikitext);
        for k, v in pairs(place) do slot[k] = v; end
        slot.state = 'ready';
    end);
    return slot;
end

return wiki;
