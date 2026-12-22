--[[
* QuestHelper - window.
*
* Styled after the CatsEyeXI VanaCore Auction House: a dark glass window with an aurora header,
* an uppercase tab row, a sidebar, a list and a detail card. Everything is drawn with the kit
* in lib/style.lua; ImGui only provides the window, scrolling children, hit areas and the
* search box.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local imgui    = require('imgui');
local logs     = require('lib.logs');
local questlog = require('lib.questlog');
local database = require('lib.database');
local wiki     = require('lib.wiki');
local steps    = require('lib.steps');
local location = require('lib.location');
local roe      = require('lib.roe');
local K        = require('lib.style');

local P, T, F = K.P, K.T, K.F;
local u32, mix = K.u32, K.mix;

local ui = {
    is_open       = { false },
    selected      = nil,          -- selected database entry
    tab           = 'active',     -- 'active' | 'search' | 'roe' | 'rov' | 'expansions'
    settings_open = false,
    exp           = nil,          -- expansion picked in the Active and Search sidebars, nil = all
    group         = 'all',        -- active tab sidebar: 'all' | 'missions' | quest log id
    search        = {
        buffer  = { '' },
        kind    = 'all',          -- 'all' | 'q' | 'm'
        log     = nil,            -- { kind = 'q'|'m', id = n } or nil
        status  = 'any',          -- 'any' | 'current' | 'complete' | 'open'
        last    = nil,
        results = {},
        total   = 0,
    },
    focus_search  = false,
    roe           = {
        buffer   = { '' },
        status   = 'current',     -- 'current' | 'complete' | 'open' | 'any'
        cat      = nil,
        selected = nil,
    },
    rov           = {
        show     = 'todo',        -- 'todo' | 'all' | 'done'
        chapter  = 0,             -- 0 = every chapter
        picked   = false,         -- the current mission was selected on first visit
    },
    open_sections = {},           -- collapsed/expanded wiki sections by title
    exp_version   = 0,
    ctx           = nil,
    t             = 0,
    last_clock    = nil,
    errors        = {},
};

local HEADER_H = 78;
local TAB_H    = 40;
local PAD      = 14;

local KIND_LABELS   = { all = 'Everything', q = 'Quests', m = 'Missions' };
local STATUS_LABELS = { any = 'Any status', current = 'Active', complete = 'Completed', open = 'Not started' };
local STATUS_ORDER  = { 'any', 'current', 'complete', 'open' };

-------------------------------------------------------------------------------
-- Children: counted, so an error inside one can still close it.
-------------------------------------------------------------------------------
local child_depth = 0;
local function begin_child(id, w, h)
    imgui.BeginChild(id, { math.max(1, w), math.max(1, h) }, 0, 0);
    child_depth = child_depth + 1;
    return imgui.GetWindowDrawList();
end
local function end_child()
    imgui.EndChild();
    child_depth = child_depth - 1;
end

-------------------------------------------------------------------------------
-- Word wrapping (cached; measuring every word every frame is slow).
-------------------------------------------------------------------------------
local wrap_cache, wrap_count = {}, 0;
local function wrap(str, font, size, max_w)
    max_w = math.max(40, math.floor(max_w));
    local key = table.concat({ str, tostring(font), size, max_w }, '\1');
    local c = wrap_cache[key];
    if (c ~= nil) then return c; end
    if (wrap_count > 3000) then wrap_cache, wrap_count = {}, 0; end
    local lines = {};
    for para in (str .. '\n'):gmatch('(.-)\n') do
        local line = '';
        for word in para:gmatch('%S+') do
            local try = line == '' and word or (line .. ' ' .. word);
            if (line ~= '' and K.measure(try, font, size) > max_w) then
                lines[#lines + 1] = line;
                line = word;
            else
                line = try;
            end
        end
        lines[#lines + 1] = line;
    end
    local _, lh = K.measure('Ag', font, size);
    lh = lh + 2;
    c = { lines = lines, lh = lh, h = #lines * lh };
    wrap_cache[key] = c;
    wrap_count = wrap_count + 1;
    return c;
end

local function draw_wrapped(dl, x, y, str, color, font, size, max_w, alpha)
    local c = wrap(str, font, size, max_w);
    for i, l in ipairs(c.lines) do
        K.text(dl, x, y + (i - 1) * c.lh, l, color, font, size, alpha);
    end
    return c.h;
end

local function wrapped_height(str, font, size, max_w)
    return wrap(str, font, size, max_w).h;
end

-------------------------------------------------------------------------------
-- Data helpers.
-------------------------------------------------------------------------------
local function zone_name(zone_id)
    local ok, name = pcall(function ()
        return AshitaCore:GetResourceManager():GetString('zones.names', zone_id);
    end);
    if (ok and name ~= nil and name ~= '') then return name; end
    return ('Zone %d'):format(zone_id);
end

local function status_of(state, e)
    if (e.external) then return 'unknown'; end
    if (e.kind == 'q') then return questlog.quest_status(state, e.log, e.id); end
    return questlog.mission_status(state, e.log, e.id);
end

local function status_look(s)
    if (s == 'current') then return 'ACTIVE', P.gold; end
    if (s == 'complete') then return 'DONE', P.ok; end
    if (s == 'unknown') then return 'NOT IN BUNDLED DATA', P.faint; end
    return 'NOT STARTED', P.faint;
end

local function wiki_slot(e, refresh)
    local ctx = ui.ctx;
    if (ctx == nil or ctx.http == nil or ctx.json == nil) then
        return { state = 'error', error = 'wiki fetching is not available' };
    end
    return wiki.get(e, ctx.http, ctx.json, refresh);
end

local function wiki_url(e)
    local slot = wiki.pages[wiki.title_for(e)];
    if (slot ~= nil and slot.page ~= nil) then return wiki.page_url(slot.page.title, slot.source); end
    return wiki.page_url(wiki.title_for(e));
end

-- Expansion of an entry: the wiki's "Expansion" field once loaded, otherwise the bundled guess.
local function entry_exp(e)
    local slot = wiki.pages[wiki.title_for(e)];
    if (slot ~= nil and slot.page ~= nil) then
        local w = logs.expansion_from_wiki(slot.page.fields['Expansion']);
        if (w ~= nil) then return w; end
    end
    return e.exp or 'base';
end

local function exp_on(key)
    local ctx = ui.ctx;
    if (ctx == nil or ctx.expansions == nil) then return true; end
    return ctx.expansions[key] ~= false;
end

local function exp_enabled(e) return exp_on(entry_exp(e)); end

-- The expansion picked in the sidebar; dropped once it is turned off in the Expansions tab.
local function picked_exp()
    if (ui.exp ~= nil and not exp_on(ui.exp)) then ui.exp = nil; end
    return ui.exp;
end
local function exp_shown(e) return exp_enabled(e) and (ui.exp == nil or entry_exp(e) == ui.exp); end

local function is_active(state, e) return status_of(state, e) == 'current'; end

-- Current step: index, reason, whether the player set it.
local function current_step(state, e, page)
    if (page == nil or #page.steps == 0 or not is_active(state, e)) then return nil; end
    local ctx = ui.ctx;
    local manual = ctx and ctx.progress and ctx.progress[database.key(e.kind, e.log, e.id)];
    if (type(manual) == 'number' and manual >= 1 and manual <= #page.steps) then
        return manual, 'set by you', true;
    end
    if (ctx ~= nil and ctx.owns ~= nil) then
        local idx, reason = steps.detect(page.steps, ctx.owns);
        if (idx ~= nil) then return idx, 'detected: ' .. reason, false; end
    end
    return 1, 'no progress items found yet, so assuming the first step', false;
end

local function set_manual_step(e, idx)
    local ctx = ui.ctx;
    if (ctx == nil or ctx.progress == nil) then return; end
    ctx.progress[database.key(e.kind, e.log, e.id)] = idx;
    if (ctx.save_progress ~= nil) then ctx.save_progress(); end
end

local function entry_label(e)
    if (e.kind == 'm' and e.label ~= nil) then return ('%s - %s'):format(e.label, e.name); end
    return e.name;
end

local function log_label(e)
    if (e.kind == 'm') then return e.log_short or e.log_name; end
    return e.log_name;
end

local function save_settings()
    local ctx = ui.ctx;
    if (ctx ~= nil and ctx.save_settings ~= nil) then ctx.save_settings(); end
end

-- One line describing where the player is in an active entry.
local function step_hint(state, e)
    local slot = wiki_slot(e, false);
    if (slot.state == 'loading' or slot.state == 'queued') then return 'Loading steps...', P.faint; end
    if (slot.state ~= 'ready') then return log_label(e), P.faint; end
    local cur = current_step(state, e, slot.page);
    if (cur == nil) then return log_label(e), P.faint; end
    return ('Step %d/%d: %s'):format(cur, #slot.page.steps, slot.page.steps[cur].text), P.dim;
end

-- Active entries, grouped: missions first, then each quest log.
local function active_rows(state)
    local rows = {};
    for _, l in ipairs(logs.missions) do
        local m = state.missions[l.id];
        if (m ~= nil and m.current ~= nil and exp_on(l.exp)) then
            local e = database.mission(l.id, m.current);
            if (e == nil) then
                rows[#rows + 1] = { group = 'missions', unknown = ('[%s] Unknown mission (id %d)'):format(l.short, m.current) };
            elseif (exp_enabled(e)) then
                rows[#rows + 1] = { group = 'missions', e = e };
            end
        end
    end
    for _, l in ipairs(logs.quests) do
        local ids = {};
        for id in pairs(state.quests[l.id].current) do ids[#ids + 1] = id; end
        -- Progression order; quests missing from the data go last.
        local function place(id)
            local e = database.quest(l.id, id);
            return e and e.order or (1e6 + id);
        end
        table.sort(ids, function (a, b) return place(a) < place(b); end);
        for _, id in ipairs(ids) do
            local e = database.quest(l.id, id);
            if (e == nil) then
                rows[#rows + 1] = { group = l.id, unknown = ('Unknown quest (id %d)'):format(id) };
            elseif (exp_enabled(e)) then
                rows[#rows + 1] = { group = l.id, e = e };
            end
        end
    end
    return rows;
end

local function group_name(g)
    if (g == 'missions') then return 'Missions'; end
    local l = logs.quest_by_id[g];
    return l and (l.name .. ' quests') or 'Quests';
end

-------------------------------------------------------------------------------
-- Small pieces.
-------------------------------------------------------------------------------
local function spinner(dl, cx, cy, r, color)
    for i = 0, 7 do
        local a = i / 8 * math.pi * 2;
        local alpha = 0.15 + 0.85 * ((i / 8 + ui.t * 1.2) % 1);
        dl:AddCircleFilled({ cx + math.cos(a) * r, cy + math.sin(a) * r }, 2, u32(color, alpha), 8);
    end
end

local function switch(dl, x, cy, on, hv)
    local tw, th = 38, 20;
    local track = on and P.accent or P.well;
    dl:AddRectFilled({ x, cy - th / 2 }, { x + tw, cy + th / 2 }, u32(track), th / 2);
    dl:AddRect({ x, cy - th / 2 }, { x + tw, cy + th / 2 }, u32(on and P.accent or P.line, 0.9 + 0.1 * (hv or 0)), th / 2, 0, 1);
    local kx = on and (x + tw - th / 2) or (x + th / 2);
    dl:AddCircleFilled({ kx, cy }, th / 2 - 3, u32(on and '#FFFFFF' or '#C9CEDB'), 20);
end

-- Sidebar row. Returns pressed.
local function side_row(dl, key, x, y, w, label, selected, count, icon_name)
    imgui.SetCursorScreenPos({ x, y });
    local pressed, _, hv = K.hit(key, w, 28);
    if (selected) then
        dl:AddRectFilled({ x, y }, { x + w, y + 28 }, u32(mix(P.card_hi, P.accent, 0.18)), 8);
        dl:AddRectFilled({ x, y + 6 }, { x + 3, y + 22 }, u32(P.accent), 2);
    elseif (hv > 0.01) then
        dl:AddRectFilled({ x, y }, { x + w, y + 28 }, u32(P.card_hi, hv * 0.8), 8);
    end
    local lx = x + 12;
    if (icon_name and K.icon(dl, x + 20, y + 14, icon_name, selected and P.accent or P.faint, T.small)) then
        lx = x + 34;
    end
    local right = count ~= nil and tostring(count) or nil;
    local rw = right and (K.measure(right, F.semi, T.tiny) + 12) or 0;
    K.text_mid(dl, lx, y + 14, K.fit(label, F.semi, T.small, w - (lx - x) - rw - 6),
        selected and P.text or mix(P.dim, P.text, hv), F.semi, T.small);
    if (right) then
        K.text_mid(dl, x + w - rw + 2, y + 14, right, selected and P.accent or P.faint, F.semi, T.tiny);
    end
    return pressed;
end

-------------------------------------------------------------------------------
-- Header and tabs.
-------------------------------------------------------------------------------
local function draw_header(dl, state, x, y, w, counts)
    K.aurora(dl, x, y, w, HEADER_H, ui.t, 16);
    K.gradient_text(dl, x + 24, y + 12, 'QUEST HELPER', P.gold, P.accent2, F.dispb, T.title);

    local sub;
    if (questlog.has_data(state)) then
        sub = ('%d active quest%s  /  %d current mission%s'):format(
            counts.quests, counts.quests == 1 and '' or 's', counts.missions, counts.missions == 1 and '' or 's');
    else
        sub = 'Change zones once to load your quest log';
    end
    local ctx = ui.ctx;
    local busy = ctx ~= nil and ctx.http ~= nil and ctx.http.busy ~= nil and ctx.http.busy();
    if (busy) then sub = sub .. '  /  fetching wiki'; end
    K.text(dl, x + 26, y + 46, sub, P.dim, F.text, T.small);

    local bs = 32;
    local bx = x + w - 20 - bs;
    local by = y + (HEADER_H - bs) / 2 - 4;
    if (K.icon_button(dl, '##qh_close', bx, by, bs, 'xmark', P.dim, 'Close', 'X')) then
        ui.is_open[1] = false;
    end
    bx = bx - bs - 6;
    if (K.icon_button(dl, '##qh_min', bx, by, bs, 'window-minimize', P.dim, 'Minimize to a pill', '_')) then
        ui.set_minimized(true);
    end
    bx = bx - bs - 6;
    if (K.icon_button(dl, '##qh_gear', bx, by, bs, 'gear', ui.settings_open and P.accent or P.dim, 'Settings', 'S')) then
        ui.settings_open = not ui.settings_open;
    end
    bx = bx - bs - 6;
    -- Update available / in progress.
    local up = ctx and ctx.update;
    local ust = up and up.updater and up.updater.state;
    if (ust == 'available' or ust == 'downloading' or ust == 'installing' or ust == 'done') then
        local label;
        if (ust == 'available') then
            label = 'UPDATE ' .. up.updater.latest.version;
        elseif (ust == 'downloading') then
            label = ('UPDATING %d/%d'):format(up.updater.progress.done, up.updater.progress.total);
        else
            label = 'RELOADING';
        end
        local uw = K.button_width(label, 'rotate-right', F.disp, T.small);
        local ux = bx - uw + bs - 4;
        if (K.button(dl, '##qh_update', ux, by + 2, uw, bs - 4, label, P.ok, ust == 'available' and 'solid' or 'ghost', 'rotate-right', F.disp, T.small)
            and ust == 'available') then
            up.install();
        end
        if (imgui.IsItemHovered() and ust == 'available') then
            K.push_font(F.text, T.small);
            imgui.SetTooltip(('Download version %s from tranquilxi.com, install it and reload the addon.'):format(up.updater.latest.version));
            imgui.PopFont();
        end
        bx = ux - bs - 6 + 4;
    end
    if (busy) then
        spinner(dl, bx + bs / 2, by + bs / 2, 8, P.cyan);
    elseif (K.icon_button(dl, '##qh_refresh', bx, by, bs, 'rotate-right', P.dim, 'Reload the wiki page of the selected entry', 'R')) then
        if (ui.selected ~= nil) then wiki_slot(ui.selected, true); end
    end

    -- Pulse line under the header.
    local ly = y + HEADER_H - 1;
    dl:AddLine({ x + 16, ly }, { x + w - 16, ly }, u32(P.line), 1);
    local px = x + 16 + ((ui.t * 0.18) % 1) * (w - 32);
    local pw = 140;
    dl:AddRectFilledMultiColor({ math.max(x + 16, px - pw), ly - 1 }, { px, ly + 1 },
        u32(P.accent, 0), u32(P.accent2, 0.9), u32(P.accent2, 0.9), u32(P.accent, 0));
end

local TABS = {
    { id = 'active',     label = 'ACTIVE',     icon = 'list-check' },
    { id = 'search',     label = 'SEARCH',     icon = 'magnifying-glass' },
    { id = 'roe',        label = 'RoE',        icon = 'star' },
    { id = 'rov',        label = 'RoV',        icon = 'music' },
    { id = 'expansions', label = 'EXPANSIONS', icon = 'layer-group' },
};

local function draw_tabs(dl, x, y, w, counts)
    local tx = x + 20;
    for _, tab in ipairs(TABS) do
        local on = ui.tab == tab.id and not ui.settings_open;
        local lw = K.measure(tab.label, F.disp, T.h2);
        local iw = F.has_icons and 22 or 0;
        local extra = 0;
        local pill = nil;
        if (tab.id == 'active' and counts.total > 0) then
            pill = tostring(counts.total);
            extra = K.pill(nil, 0, 0, pill, P.accent, P.ink) + 8;
        elseif (tab.id == 'roe' and (counts.roe or 0) > 0) then
            pill = tostring(counts.roe);
            extra = K.pill(nil, 0, 0, pill, P.accent, P.ink) + 8;
        elseif (tab.id == 'rov' and counts.rov ~= nil) then
            pill = counts.rov;
            extra = K.pill(nil, 0, 0, pill, P.accent, P.ink) + 8;
        end
        local tw = iw + lw + extra + 16;
        imgui.SetCursorScreenPos({ tx, y });
        local pressed, _, hv = K.hit('##qh_tab_' .. tab.id, tw, TAB_H);
        if (pressed) then
            ui.tab = tab.id;
            ui.settings_open = false;
            if (tab.id == 'search' or tab.id == 'roe') then ui.focus_search = true; end
        end
        local col = on and P.text or mix(P.dim, P.text, hv * 0.7);
        local cy = y + TAB_H / 2;
        if (iw > 0) then K.icon(dl, tx + 8 + 7, cy, tab.icon, on and P.gold or col, T.small); end
        K.text_mid(dl, tx + 8 + iw, cy, tab.label, col, F.disp, T.h2);
        if (pill) then
            local _, ph = K.pill(nil, 0, 0, pill, P.accent, P.ink);
            K.pill(dl, tx + 8 + iw + lw + 8, cy - ph / 2, pill, on and P.accent or P.card_hi, on and P.ink or P.dim);
        end
        if (on) then
            dl:AddRectFilledMultiColor({ tx + 6, y + TAB_H - 3 }, { tx + tw - 6, y + TAB_H - 1 },
                u32(P.gold), u32(P.accent2), u32(P.accent2), u32(P.gold));
        end
        tx = tx + tw + 10;
    end

    -- Search box on the right of the tab row.
    if ((ui.tab == 'search' or ui.tab == 'roe') and not ui.settings_open) then
        local sw = math.min(380, w - (tx - x) - 30);
        if (sw > 120) then
            imgui.SetCursorScreenPos({ x + w - 20 - sw, y + 4 });
            if (ui.focus_search) then
                imgui.SetKeyboardFocusHere();
                ui.focus_search = false;
            end
            imgui.SetNextItemWidth(sw);
            K.push_font(F.text, T.body);
            imgui.PushStyleColor(ImGuiCol_TextDisabled, K.rgba(P.faint));
            if (ui.tab == 'roe') then
                imgui.InputTextWithHint('##qh_roe_search', 'Search records by name, category or zone...', ui.roe.buffer, 256);
            else
                imgui.InputTextWithHint('##qh_search', 'Search name, area, mission number or NPC...', ui.search.buffer, 256);
            end
            imgui.PopStyleColor();
            imgui.PopFont();
        end
    end
end

-------------------------------------------------------------------------------
-- Sidebars.
-------------------------------------------------------------------------------
-- Expansion rows for a sidebar. counts: entries per expansion (rows without any are left out),
-- or nil to list every expansion that is turned on. Returns the next y.
local function side_expansions(cdl, x, cy, w, counts)
    cy = K.section(cdl, x + 12, cy, w - 24, 'EXPANSION', 'layer-group');
    local picked = picked_exp();
    if (side_row(cdl, '##qh_x_all', x + 8, cy, w - 16, 'All expansions', picked == nil, counts and counts.all)) then ui.exp = nil; end
    cy = cy + 30;
    for _, l in ipairs(logs.expansions) do
        local n = counts and (counts[l.key] or 0);
        if (exp_on(l.key) and (n == nil or n > 0 or picked == l.key)) then
            local name = l.key == 'base' and 'Original' or l.name;
            if (side_row(cdl, '##qh_x_' .. l.key, x + 8, cy, w - 16, name, picked == l.key, n)) then ui.exp = l.key; end
            cy = cy + 30;
        end
    end
    return cy;
end

-- Active rows in the picked expansion, and how many rows each expansion has.
local function rows_in_expansion(rows)
    local picked = picked_exp();
    local out, counts = {}, { all = #rows };
    for _, r in ipairs(rows) do
        local x = r.e and entry_exp(r.e);
        if (x) then counts[x] = (counts[x] or 0) + 1; end
        if (picked == nil or x == picked) then out[#out + 1] = r; end
    end
    return out, counts;
end

-- Logs that have something in the picked expansion: { ['q0'] = true, ... }. Cached.
local exp_logs = { key = nil, set = {} };
local function logs_in_expansion()
    local key = tostring(picked_exp()) .. ui.exp_version;
    if (exp_logs.key ~= key) then
        exp_logs.key, exp_logs.set = key, {};
        for _, list in ipairs({ database.quests, database.missions }) do
            for _, e in ipairs(list) do
                if (exp_shown(e)) then exp_logs.set[e.kind .. e.log] = true; end
            end
        end
    end
    return exp_logs.set;
end

local function draw_sidebar_active(dl, x, y, w, h, rows, exp_counts)
    K.panel(dl, x, y, w, h, P.glass, 12);
    imgui.SetCursorScreenPos({ x, y });
    local cdl = begin_child('##qh_side_a', w, h);
    local cy = y + 10 - imgui.GetScrollY();
    cy = K.section(cdl, x + 12, cy, w - 24, 'SHOW', 'flag');

    local counts, order = { all = 0 }, {};
    for _, r in ipairs(rows) do
        counts.all = counts.all + 1;
        if (counts[r.group] == nil) then counts[r.group] = 0; order[#order + 1] = r.group; end
        counts[r.group] = counts[r.group] + 1;
    end
    if (side_row(cdl, '##qh_g_all', x + 8, cy, w - 16, 'Everything', ui.group == 'all', counts.all, 'compass')) then ui.group = 'all'; end
    cy = cy + 30;
    for _, g in ipairs(order) do
        local icon_name = g == 'missions' and 'crown' or 'scroll';
        if (side_row(cdl, '##qh_g_' .. tostring(g), x + 8, cy, w - 16, group_name(g), ui.group == g, counts[g], icon_name)) then
            ui.group = g;
        end
        cy = cy + 30;
    end
    if (ui.group ~= 'all' and counts[ui.group] == nil) then ui.group = 'all'; end
    cy = side_expansions(cdl, x, cy + 6, w, exp_counts);
    imgui.SetCursorScreenPos({ x, cy + 6 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

local function draw_sidebar_search(dl, x, y, w, h)
    local s = ui.search;
    K.panel(dl, x, y, w, h, P.glass, 12);
    imgui.SetCursorScreenPos({ x, y });
    local cdl = begin_child('##qh_side_s', w, h);
    local cy = y + 10 - imgui.GetScrollY();
    local rx, rw = x + 8, w - 16;

    cy = K.section(cdl, x + 12, cy, w - 24, 'SHOW', 'flag');
    for _, k in ipairs({ 'all', 'q', 'm' }) do
        if (side_row(cdl, '##qh_k_' .. k, rx, cy, rw, KIND_LABELS[k], s.kind == k)) then
            s.kind = k;
            if (s.log ~= nil and k ~= 'all' and s.log.kind ~= k) then s.log = nil; end
        end
        cy = cy + 30;
    end
    cy = side_expansions(cdl, x, cy + 6, w, nil);
    local has = logs_in_expansion();
    if (ui.exp ~= nil and s.log ~= nil and not has[s.log.kind .. s.log.id]) then s.log = nil; end
    cy = cy + 6;
    cy = K.section(cdl, x + 12, cy, w - 24, 'STATUS', 'circle-check');
    for _, k in ipairs(STATUS_ORDER) do
        if (side_row(cdl, '##qh_st_' .. k, rx, cy, rw, STATUS_LABELS[k], s.status == k)) then s.status = k; end
        cy = cy + 30;
    end
    cy = cy + 6;
    cy = K.section(cdl, x + 12, cy, w - 24, 'LOG', 'book-open');
    if (side_row(cdl, '##qh_l_all', rx, cy, rw, 'All logs', s.log == nil)) then s.log = nil; end
    cy = cy + 30;
    if (s.kind ~= 'm') then
        for _, l in ipairs(logs.quests) do
            if (ui.exp == nil or has['q' .. l.id]) then
                local sel = s.log ~= nil and s.log.kind == 'q' and s.log.id == l.id;
                if (side_row(cdl, '##qh_lq' .. l.id, rx, cy, rw, l.name, sel)) then s.log = { kind = 'q', id = l.id }; end
                cy = cy + 30;
            end
        end
    end
    if (s.kind ~= 'q') then
        for _, l in ipairs(logs.missions) do
            if (exp_on(l.exp) and (ui.exp == nil or has['m' .. l.id])) then
                local sel = s.log ~= nil and s.log.kind == 'm' and s.log.id == l.id;
                if (side_row(cdl, '##qh_lm' .. l.id, rx, cy, rw, l.name, sel)) then s.log = { kind = 'm', id = l.id }; end
                cy = cy + 30;
            end
        end
    end
    imgui.SetCursorScreenPos({ x, cy + 6 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

-------------------------------------------------------------------------------
-- The list.
-------------------------------------------------------------------------------
local ROW_H, HEAD_H, GAP = 54, 26, 6;

-- items: { e = entry, sub = text, sub_color = colour } or { header = text } or { unknown = text }
local function draw_list(dl, state, x, y, w, h, items, caption, empty)
    K.panel(dl, x, y, w, h, P.glass, 12);
    K.text_mid(dl, x + 16, y + 18, caption, P.dim, F.semi, T.small);
    local ly = y + 34;
    imgui.SetCursorScreenPos({ x, ly });
    local cdl = begin_child('##qh_list_' .. ui.tab, w, h - 38);
    local sy = imgui.GetScrollY();
    local top = ly + 4 - sy;
    local view_top, view_bot = ly, y + h;
    local cy = top;

    if (#items == 0) then
        draw_wrapped(cdl, x + 18, cy + 10, empty, P.faint, F.text, T.small, w - 36);
    end

    for i, it in ipairs(items) do
        local rh = it.header and HEAD_H or ROW_H;
        local visible = cy + rh >= view_top and cy <= view_bot;
        if (visible) then
            local rx, rw = x + 8, w - 16;
            if (it.header) then
                K.text_mid(cdl, rx + 6, cy + rh / 2 + 2, it.header, P.accent2, F.disp, T.small);
            elseif (it.unknown) then
                cdl:AddRectFilled({ rx, cy }, { rx + rw, cy + rh }, u32(P.card, 0.6), 10);
                K.text_mid(cdl, rx + 14, cy + rh / 2, it.unknown, P.faint, F.text, T.small);
            elseif (it.r) then
                local r = it.r;
                imgui.SetCursorScreenPos({ rx, cy });
                local pressed, _, hv = K.hit('##qh_row' .. i, rw, rh);
                if (pressed) then ui.roe.selected = r; end
                local sel = ui.roe.selected == r;
                cdl:AddRectFilled({ rx, cy }, { rx + rw, cy + rh }, u32(sel and P.card_hi or mix(P.card, P.card_hi, hv)), 10);
                if (sel) then
                    cdl:AddRect({ rx, cy }, { rx + rw, cy + rh }, u32(P.accent, 0.7), 10, 0, 1);
                    cdl:AddRectFilled({ rx, cy + 10 }, { rx + 3, cy + rh - 10 }, u32(P.accent), 2);
                end
                local label, col = it.status[1], it.status[2];
                local pw = K.pill(nil, 0, 0, label, col, P.ink);
                K.pill(cdl, rx + rw - pw - 10, cy + 9, label, mix(P.card_hi, col, 0.22), col);
                K.text(cdl, rx + 14, cy + 8, K.fit(r.name, F.semi, T.body, rw - 38 - pw), P.text, F.semi, T.body);
                local sub = it.sub or r.cat;
                if (it.frac ~= nil) then
                    local bw = 90;
                    local bx2 = rx + rw - bw - 12;
                    cdl:AddRectFilled({ bx2, cy + 37 }, { bx2 + bw, cy + 42 }, u32(P.well), 3);
                    cdl:AddRectFilledMultiColor({ bx2, cy + 37 }, { bx2 + math.max(3, bw * it.frac), cy + 42 },
                        u32(P.gold), u32(P.accent2), u32(P.accent2), u32(P.gold));
                    K.text(cdl, rx + 14, cy + 31, K.fit(sub, F.text, T.small, rw - 40 - bw), P.dim, F.text, T.small);
                else
                    K.text(cdl, rx + 14, cy + 31, K.fit(sub, F.text, T.small, rw - 28), P.faint, F.text, T.small);
                end
            else
                local e = it.e;
                imgui.SetCursorScreenPos({ rx, cy });
                local pressed, _, hv = K.hit('##qh_row' .. i, rw, rh);
                if (pressed) then ui.selected = e; end
                local sel = ui.selected == e;
                cdl:AddRectFilled({ rx, cy }, { rx + rw, cy + rh }, u32(sel and P.card_hi or mix(P.card, P.card_hi, hv)), 10);
                if (sel) then
                    cdl:AddRect({ rx, cy }, { rx + rw, cy + rh }, u32(P.accent, 0.7), 10, 0, 1);
                    cdl:AddRectFilled({ rx, cy + 10 }, { rx + 3, cy + rh - 10 }, u32(P.accent), 2);
                end
                local label, col = status_look(status_of(state, e));
                local pw, ph = K.pill(nil, 0, 0, label, col, P.ink);
                K.pill(cdl, rx + rw - pw - 10, cy + 9, label, mix(P.card_hi, col, 0.22), col);
                local tw = rw - 28 - pw - 10;
                K.text(cdl, rx + 14, cy + 8, K.fit(entry_label(e), F.semi, T.body, tw), P.text, F.semi, T.body);
                local sub, sub_col = it.sub or log_label(e), it.sub_color or P.faint;
                K.text(cdl, rx + 14, cy + 31, K.fit(sub, F.text, T.small, rw - 28), sub_col, F.text, T.small);
            end
        end
        cy = cy + rh + (it.header and 0 or GAP);
    end
    imgui.SetCursorScreenPos({ x, cy + 4 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

local function active_items(state, rows)
    local items = {};
    local last_group = nil;
    for _, r in ipairs(rows) do
        if (ui.group == 'all' or ui.group == r.group) then
            if (ui.group == 'all' and r.group ~= last_group) then
                items[#items + 1] = { header = group_name(r.group):upper() };
                last_group = r.group;
            end
            if (r.e ~= nil) then
                local sub, col = step_hint(state, r.e);
                items[#items + 1] = { e = r.e, sub = sub, sub_color = col };
            else
                items[#items + 1] = { unknown = r.unknown };
            end
        end
    end
    return items;
end

local function search_items(state)
    local s = ui.search;
    local query = s.buffer[1] or '';
    local cache_key = table.concat({
        query, s.kind, s.log and (s.log.kind .. s.log.id) or '-', s.status, ui.exp_version, picked_exp() or '-',
    }, '|');
    if (cache_key ~= s.last or s.status ~= 'any') then
        local kind, log_id = s.kind, nil;
        if (s.log ~= nil) then kind, log_id = s.log.kind, s.log.id; end
        s.results, s.total = database.search(query, {
            kind = kind,
            log = log_id,
            status = s.status,
            status_fn = function (e) return status_of(state, e); end,
            filter = exp_shown,
            limit = 2000,
        });
        s.last = cache_key;
    end
    local items = {};
    -- Without search words the list is in progression order, log by log: name each log.
    local grouped = s.log == nil and query:find('%S') == nil;
    local last;
    for _, e in ipairs(s.results) do
        if (grouped and last ~= e.kind .. e.log) then
            last = e.kind .. e.log;
            items[#items + 1] = { header = (e.kind == 'q' and '%s quests' or '%s missions'):format(e.log_name):upper() };
        end
        items[#items + 1] = { e = e, sub = ('%s  /  %s'):format(e.kind == 'q' and 'Quest' or 'Mission', log_label(e)) };
    end
    local caption = ('%d match%s'):format(s.total, s.total == 1 and '' or 'es');
    if (s.total > #s.results) then caption = caption .. (' (showing %d, refine your search)'):format(#s.results); end
    return items, caption;
end

-------------------------------------------------------------------------------
-- The detail card.
-------------------------------------------------------------------------------
-- Hover card for a walkthrough step: zone, map number, grid square on a mini map grid.
local function location_tip_body(loc, active, pending)
    local W, PADX = 236, 14;
    local dl = imgui.GetWindowDrawList();
    local x0, y0 = imgui.GetCursorScreenPos();
    local x, y = x0 + PADX, y0 + 12;
    local iw = W - PADX * 2;
    K.text(dl, x, y, 'LOCATION', P.accent2, F.disp, T.small);
    y = y + 20;
    if (pending) then
        spinner(dl, x + 6, y + 8, 5, P.cyan);
        K.text(dl, x + 18, y, 'Looking up the NPCs on BG Wiki...', P.dim, F.text, T.tiny);
        y = y + 20;
    end
    if (not location.has(loc)) then
        if (not pending) then
            y = y + draw_wrapped(dl, x, y, 'No zone or map position found for this step on the wiki.', P.faint, F.text, T.small, iw) + 4;
        end
    else
        if (loc.zone ~= nil) then
            local zx = x;
            if (K.icon(dl, x + 6, y + 9, 'location-dot', P.cyan, T.small)) then zx = x + 18; end
            y = y + draw_wrapped(dl, zx, y, loc.zone, P.text, F.semi, T.body, iw - (zx - x)) + 2;
            if (loc.zone_from == 'wiki') then
                y = y + draw_wrapped(dl, x, y, ('From the BG Wiki page of %s%s'):format(loc.wiki_name or 'a linked page',
                    loc.position and (' (position ' .. loc.position .. ')') or ''), P.faint, F.text, T.tiny, iw) + 2;
            elseif (loc.zone_from == 'start') then
                y = y + draw_wrapped(dl, x, y, 'Where the quest starts (wiki page header)', P.faint, F.text, T.tiny, iw) + 2;
            elseif (loc.zone_from == 'step') then
                y = y + draw_wrapped(dl, x, y, 'Named in this step on the wiki', P.faint, F.text, T.tiny, iw) + 2;
            elseif (loc.zone_from == 'earlier') then
                y = y + draw_wrapped(dl, x, y, 'Same area as an earlier step', P.faint, F.text, T.tiny, iw) + 2;
            elseif (loc.zone_from == 'npc') then
                y = y + draw_wrapped(dl, x, y, 'Where ' .. (loc.npc or 'the NPC') .. ' stands (server data)', P.faint, F.text, T.tiny, iw) + 2;
            end
            y = y + 4;
        end
        local parts = {};
        if (loc.map ~= nil) then parts[#parts + 1] = ('Map %d'):format(loc.map); end
        if (loc.grid ~= nil) then parts[#parts + 1] = 'Square ' .. loc.grid.label; end
        if (#parts > 0) then
            K.text(dl, x, y, table.concat(parts, '  /  '), P.gold, F.semi, T.small);
            y = y + 20;
        end
        if (loc.npc ~= nil) then
            y = y + draw_wrapped(dl, x, y, 'NPC: ' .. loc.npc, P.dim, F.text, T.small, iw) + 4;
        end
        if (loc.grid ~= nil) then
            -- Mini map grid: columns A-P, rows 1-15, the step's square lit.
            local cs = 12;
            local gx, gy = x + 14, y + 14;
            local gw, gh = cs * 16, cs * 15;
            dl:AddRectFilled({ gx, gy }, { gx + gw, gy + gh }, u32(P.well), 4);
            for c = 0, 16 do
                dl:AddLine({ gx + c * cs, gy }, { gx + c * cs, gy + gh }, u32(P.line, c % 4 == 0 and 0.9 or 0.45), 1);
            end
            for r = 0, 15 do
                dl:AddLine({ gx, gy + r * cs }, { gx + gw, gy + r * cs }, u32(P.line, r % 5 == 0 and 0.9 or 0.45), 1);
            end
            local col, row = loc.grid.col, loc.grid.row;
            local cx, cy = gx + (col - 1) * cs, gy + (row - 1) * cs;
            dl:AddRectFilled({ cx - cs, gy }, { cx + cs * 2, gy + gh }, u32(P.gold, 0.05), 0);
            dl:AddRectFilled({ gx, cy - cs }, { gx + gw, cy + cs * 2 }, u32(P.gold, 0.05), 0);
            for k = 3, 1, -1 do
                dl:AddCircleFilled({ cx + cs / 2, cy + cs / 2 }, cs * 0.5 + k * 3, u32(P.gold, 0.08), 16);
            end
            dl:AddRectFilled({ cx + 1, cy + 1 }, { cx + cs, cy + cs }, u32(P.gold), 2);
            K.text_center(dl, cx - 8, gy - 7, cs + 16, string.char(64 + col), P.gold, F.semi, T.tiny);
            K.text_mid(dl, gx - 13, cy + cs / 2, tostring(row), P.gold, F.semi, T.tiny);
            y = gy + gh + 8;
        end
    end
    if (active) then
        y = y + 2;
        dl:AddLine({ x, y }, { x + iw, y }, u32(P.line), 1);
        y = y + 6;
        y = y + draw_wrapped(dl, x, y, 'Click to mark this as your current step.', P.faint, F.text, T.tiny, iw);
    end
    imgui.Dummy({ W, y - y0 + 10 });
end

local function draw_location_tip(loc, active, pending)
    imgui.BeginTooltip();
    local ok, err = pcall(location_tip_body, loc, active, pending);
    imgui.EndTooltip();
    if (not ok) then error(err, 0); end
end

local function draw_walkthrough(cdl, state, e, page, x, cy, w)
    local cur, reason, manual = current_step(state, e, page);
    cy = K.section(cdl, x, cy, w, 'WALKTHROUGH', 'map');

    if (cur ~= nil) then
        local n = #page.steps;
        local bw = w;
        cdl:AddRectFilled({ x, cy }, { x + bw, cy + 6 }, u32(P.well), 3);
        local fw = math.max(6, bw * cur / n);
        cdl:AddRectFilledMultiColor({ x, cy }, { x + fw, cy + 6 }, u32(P.gold), u32(P.accent2), u32(P.accent2), u32(P.gold));
        cy = cy + 12;
        local line = ('Step %d of %d  /  %s'):format(cur, n, reason);
        if (manual) then
            local bwid = K.button_width('Auto-detect', 'wand-magic-sparkles', F.semi, T.tiny);
            local lh = draw_wrapped(cdl, x, cy + 4, line, P.dim, F.text, T.small, w - bwid - 10);
            if (K.button(cdl, '##qh_auto', x + w - bwid, cy, bwid, 26, 'Auto-detect', P.cyan, 'ghost', 'wand-magic-sparkles', F.semi, T.tiny)) then
                set_manual_step(e, nil);
            end
            cy = cy + math.max(lh + 4, 26) + 8;
        else
            cy = cy + draw_wrapped(cdl, x, cy, line, P.dim, F.text, T.small, w) + 8;
        end
    end

    local active = is_active(state, e);
    local locs = location.for_page(page, e);
    for li, l in ipairs(page.walkthrough and page.walkthrough.lines or {}) do
        local i = l.step;
        if (i ~= nil) then
            local loc = (page.resolved and page.resolved[i]) or locs[i];
            local tag = loc and loc.grid and loc.grid.label or nil;
            local tag_w = tag and (K.pill(nil, 0, 0, tag, P.card_hi, P.dim, nil, nil, 'location-dot') + 6) or 0;
            local tx, tw = x + 34, w - 44 - tag_w;
            local th = wrapped_height(l.text, F.text, T.small, tw);
            local bh = math.max(30, th + 14);
            local is_cur, done = cur ~= nil and i == cur, cur ~= nil and i < cur;
            imgui.SetCursorScreenPos({ x, cy });
            local pressed, hovered, hv = K.hit('##qh_step' .. li, w, bh);
            if (active and pressed) then set_manual_step(e, i); end
            if (hovered) then
                local ctx = ui.ctx;
                local pending;
                loc, pending = location.resolve(page, e, i, function (t)
                    return wiki.place(t, ctx and ctx.http, ctx and ctx.json);
                end);
                K.push_font(F.text, T.small);
                draw_location_tip(loc, active, pending);
                imgui.PopFont();
            end
            if (tag) then
                K.pill(cdl, x + w - tag_w + 6, cy + 7, tag, mix(P.card_hi, P.cyan, 0.12 + 0.2 * hv), mix(P.dim, P.cyan, 0.5), nil, nil, 'location-dot');
            end
            if (is_cur) then
                cdl:AddRectFilled({ x - 4, cy }, { x + w + 4, cy + bh }, u32(P.gold, 0.08), 9);
                cdl:AddRect({ x - 4, cy }, { x + w + 4, cy + bh }, u32(P.gold, 0.55), 9, 0, 1);
            elseif (hv > 0.01) then
                cdl:AddRectFilled({ x - 4, cy }, { x + w + 4, cy + bh }, u32(P.card_hi, hv * 0.7), 9);
            end
            local bx, by = x + 12, cy + 15;
            local fill = is_cur and P.gold or (done and mix(P.card_hi, P.ok, 0.25) or P.card_hi);
            cdl:AddCircleFilled({ bx, by }, 10, u32(fill), 20);
            if (done and K.icon(cdl, bx, by, 'check', P.ok, T.tiny)) then
                -- drawn
            else
                K.text_center(cdl, bx - 10, by, 20, tostring(i), is_cur and P.ink or (done and P.ok or P.dim), F.bold, T.tiny);
            end
            draw_wrapped(cdl, tx, cy + 7, l.text, is_cur and P.text or (done and P.dim or mix(P.dim, P.text, 0.6)), is_cur and F.semi or F.text, T.small, tw);
            cy = cy + bh + 4;
        elseif (l.depth == 0) then
            cy = cy + 4;
            cy = cy + draw_wrapped(cdl, x, cy, l.text, P.accent2, F.semi, T.small, w) + 4;
        else
            local ix = x + 34 + 12 * (l.depth - 1);
            cdl:AddCircleFilled({ ix - 7, cy + 8 }, 2, u32(P.faint), 8);
            cy = cy + draw_wrapped(cdl, ix, cy, l.text, P.dim, F.text, T.small, w - (ix - x)) + 3;
        end
    end
    return cy + 6;
end

-- A collapsible section. Returns the next y and whether it is open.
local function fold(cdl, key, title, x, cy, w, default_open)
    local open = ui.open_sections[key];
    if (open == nil) then open = default_open == true; end
    imgui.SetCursorScreenPos({ x, cy });
    local pressed, _, hv = K.hit('##qh_fold_' .. key, w, 26);
    if (pressed) then open = not open; ui.open_sections[key] = open; end
    cdl:AddRectFilled({ x, cy }, { x + w, cy + 26 }, u32(mix(P.card, P.card_hi, hv)), 8);
    local lx = x + 10;
    if (K.icon(cdl, x + 16, cy + 13, open and 'chevron-down' or 'chevron-right', P.accent2, T.tiny)) then
        lx = x + 28;
    else
        K.text_mid(cdl, x + 10, cy + 13, open and '-' or '+', P.accent2, F.bold, T.small);
        lx = x + 24;
    end
    K.text_mid(cdl, lx, cy + 13, title:upper(), mix(P.dim, P.text, hv), F.disp, T.small);
    return cy + 32, open;
end

-- Previous / next in the chain, from the wiki page header.
local function chain_target(e, link)
    local found = database.find_by_title({ link.title, link.label }, e);
    if (found ~= nil) then return found; end
    -- Not in the bundled data (another server's content, a renamed quest): show the wiki page anyway.
    return {
        kind = e.kind, log = e.log, id = -1, name = link.label, wiki = link.title, npcs = {},
        log_name = e.log_name, external = true,
    };
end

local function draw_chain(cdl, e, page, x, cy, w)
    local prev, nxt = page.chain and page.chain['Previous'], page.chain and page.chain['Next'];
    if (prev == nil and nxt == nil) then return cy; end
    cy = K.section(cdl, x, cy, w, 'IN THIS CHAIN', 'list-check');
    local cw = (w - 8) / 2;
    local ch = 50;
    for idx, side in ipairs({ { 'Previous', prev }, { 'Next', nxt } }) do
        local link = side[2];
        local cx = x + (idx - 1) * (cw + 8);
        local right = idx == 2;
        if (link == nil) then
            cdl:AddRect({ cx, cy }, { cx + cw, cy + ch }, u32(P.line, 0.6), 10, 0, 1);
            K.text_mid(cdl, cx + 14, cy + ch / 2, right and 'End of the chain' or 'Start of the chain', P.faint, F.text, T.small);
        else
            imgui.SetCursorScreenPos({ cx, cy });
            local pressed, hovered, hv = K.hit('##qh_chain_' .. side[1], cw, ch);
            cdl:AddRectFilled({ cx, cy }, { cx + cw, cy + ch }, u32(mix(P.card_hi, P.accent, 0.08 + 0.12 * hv)), 10);
            cdl:AddRect({ cx, cy }, { cx + cw, cy + ch }, u32(mix(P.line, P.accent, 0.3 + 0.6 * hv)), 10, 0, 1);
            local kicker = right and 'NEXT' or 'PREVIOUS';
            local arrow_w = F.has_icons and 18 or 0;
            local tx = right and (cx + 14) or (cx + 14 + arrow_w);
            if (F.has_icons) then
                K.icon(cdl, right and (cx + cw - 16) or (cx + 16), cy + ch / 2, right and 'chevron-right' or 'chevron-left', mix(P.dim, P.accent, hv), T.small);
            end
            K.text(cdl, tx, cy + 8, kicker, P.accent2, F.disp, T.tiny);
            K.text(cdl, tx, cy + 25, K.fit(link.label, F.semi, T.small, cw - 28 - arrow_w), mix(P.text, P.accent, hv * 0.3), F.semi, T.small);
            if (pressed) then
                ui.selected = chain_target(e, link);
            end
            if (hovered) then
                K.push_font(F.text, T.small);
                imgui.SetTooltip(('Open %s (%s)'):format(link.label, link.title));
                imgui.PopFont();
            end
        end
    end
    return cy + ch + 12;
end

local function draw_details(dl, state, x, y, w, h)
    K.panel(dl, x, y, w, h, P.card, 12);
    local e = ui.selected;
    if (e == nil) then
        local msg = 'Select a quest or mission to see its details and walkthrough.';
        K.icon(dl, x + w / 2, y + h / 2 - 30, 'book-open', P.faint, T.title);
        local mw = K.measure(msg, F.text, T.small);
        K.text(dl, x + (w - math.min(mw, w - 40)) / 2, y + h / 2, K.fit(msg, F.text, T.small, w - 40), P.faint, F.text, T.small);
        return;
    end

    imgui.SetCursorScreenPos({ x + 1, y + 1 });
    local cdl = begin_child('##qh_detail', w - 2, h - 2);
    local ix, iw = x + 22, w - 44 - 8;
    local cy = y + 18 - imgui.GetScrollY();

    -- Kicker and title.
    local kicker = ((e.kind == 'q' and 'QUEST' or 'MISSION') .. '  /  ' .. (e.log_name or '')):upper();
    K.text(cdl, ix, cy, K.fit(kicker, F.disp, T.small, iw), P.accent2, F.disp, T.small);
    cy = cy + 20;
    cy = cy + draw_wrapped(cdl, ix, cy, entry_label(e), P.text, F.dispb, T.h1, iw) + 8;

    -- Pills.
    local px = ix;
    local function add_pill(label, bg, fg, icon_name)
        local pw = K.pill(nil, 0, 0, label, bg, fg, nil, nil, icon_name);
        if (px + pw > ix + iw) then px = ix; cy = cy + 26; end
        K.pill(cdl, px, cy, label, bg, fg, nil, nil, icon_name);
        px = px + pw + 6;
    end
    local slabel, scol = status_look(status_of(state, e));
    add_pill(slabel, mix(P.card_hi, scol, 0.25), scol);
    local xexp = logs.expansion_by_key[entry_exp(e)];
    if (xexp ~= nil) then
        if (exp_enabled(e)) then
            add_pill(xexp.name:upper(), mix(P.card_hi, P.accent, 0.25), P.accent);
        else
            add_pill(xexp.name:upper() .. ' (HIDDEN)', mix(P.card_hi, P.danger, 0.25), P.danger);
        end
    end
    if (e.approx) then add_pill('NAME FROM ID', mix(P.card_hi, P.warn, 0.2), P.warn); end
    cy = cy + 30;

    if (e.note ~= nil) then
        cy = cy + draw_wrapped(cdl, ix, cy, e.note, P.dim, F.text, T.small, iw) + 8;
    end
    if (e.rov ~= nil) then
        local r, kw = e.rov, 104;
        local chap = database.rov_chapters[r.chapter];
        local rows = {
            { 'Chapter', ('%d%s'):format(r.chapter, chap and ('  /  ' .. chap) or '') },
            { 'Type', r.type },
            { 'Reward', r.reward },
            { 'Needs first', r.needs },
        };
        for _, kv in ipairs(rows) do
            if (kv[2] ~= nil and kv[2] ~= '') then
                K.text(cdl, ix, cy, kv[1], P.faint, F.semi, T.small);
                local col = kv[1] == 'Needs first' and P.warn or P.text;
                cy = cy + math.max(18, draw_wrapped(cdl, ix + kw, cy, kv[2], col, F.text, T.small, iw - kw)) + 6;
            end
        end
        cy = cy + 6;
    end

    -- Buttons.
    local b1 = K.button_width('Open wiki', 'arrow-up-right-from-square');
    if (K.button(cdl, '##qh_open', ix, cy, b1, 30, 'Open wiki', P.accent, 'solid', 'arrow-up-right-from-square')) then
        ashita.misc.open_url(wiki_url(e));
    end
    local b2 = K.button_width('Copy link', 'copy');
    if (K.button(cdl, '##qh_copy', ix + b1 + 8, cy, b2, 30, 'Copy link', P.cyan, 'ghost', 'copy')) then
        imgui.SetClipboardText(wiki_url(e));
    end
    cy = cy + 44;

    -- Wiki content.
    local slot = wiki_slot(e, false);
    if (slot.state == 'queued' or slot.state == 'loading') then
        spinner(cdl, ix + 10, cy + 10, 7, P.cyan);
        K.text_mid(cdl, ix + 28, cy + 10, 'Loading the walkthrough from the wiki...', P.dim, F.text, T.small);
        cy = cy + 34;
    elseif (slot.state == 'error') then
        cdl:AddRectFilled({ ix, cy }, { ix + iw, cy + 4 }, u32(P.danger, 0.6), 2);
        cy = cy + 10;
        cy = cy + draw_wrapped(cdl, ix, cy, 'Could not load the wiki page: ' .. tostring(slot.error), P.danger, F.text, T.small, iw) + 8;
        local rb = K.button_width('Retry', 'rotate-right');
        if (K.button(cdl, '##qh_retry', ix, cy, rb, 28, 'Retry', P.danger, 'ghost', 'rotate-right')) then
            wiki_slot(e, true);
        end
        cy = cy + 40;
    else
        local page = slot.page;
        -- Fields.
        local any = false;
        local function shown(f)
            return page.fields[f[1]] ~= nil and not (page.chain and page.chain[f[1]]);
        end
        for _, f in ipairs(wiki.HEADER_FIELDS) do
            if (shown(f)) then any = true; break; end
        end
        cy = draw_chain(cdl, e, page, ix, cy, iw);
        if (any) then
            cy = K.section(cdl, ix, cy, iw, 'DETAILS', 'circle-info');
            local kw = 104;
            for _, f in ipairs(wiki.HEADER_FIELDS) do
                local v = shown(f) and page.fields[f[1]] or nil;
                if (v ~= nil) then
                    K.text(cdl, ix, cy, f[2], P.faint, F.semi, T.small);
                    cy = cy + math.max(18, draw_wrapped(cdl, ix + kw, cy, v, P.text, F.text, T.small, iw - kw)) + 6;
                end
            end
            cy = cy + 8;
        end

        if (#page.steps > 0) then
            cy = draw_walkthrough(cdl, state, e, page, ix, cy, iw);
        end

        for _, sec in ipairs(page.sections) do
            if (not sec.is_walkthrough and #sec.lines > 0) then
                local open;
                cy, open = fold(cdl, 'sec_' .. sec.title, sec.title, ix, cy, iw, false);
                if (open) then
                    for _, l in ipairs(sec.lines) do
                        local lx = ix + 10 + 14 * l.depth;
                        if (l.depth > 0) then cdl:AddCircleFilled({ lx - 8, cy + 8 }, 2, u32(P.faint), 8); end
                        if (l.label) then
                            cy = cy + 4 + draw_wrapped(cdl, lx, cy + 4, l.text, P.accent2, F.semi, T.small, iw - (lx - ix)) + 2;
                        else
                            cy = cy + draw_wrapped(cdl, lx, cy, l.text, l.depth > 0 and P.text or P.dim, F.text, T.small, iw - (lx - ix)) + 4;
                        end
                    end
                    cy = cy + 6;
                end
            end
        end
    end

    -- NPCs from the server data.
    if (#e.npcs > 0) then
        local open;
        cy, open = fold(cdl, 'npcs', ('Related NPCs (%d)'):format(#e.npcs), ix, cy, iw, false);
        if (open) then
            for _, npc in ipairs(e.npcs) do
                K.icon(cdl, ix + 16, cy + 8, 'location-dot', P.cyan, T.tiny);
                K.text(cdl, ix + 30, cy, npc.name, P.text, F.semi, T.small);
                local nw = K.measure(npc.name, F.semi, T.small);
                K.text(cdl, ix + 38 + nw, cy, zone_name(npc.zone), P.dim, F.text, T.small);
                cy = cy + 22;
            end
            cy = cy + 6;
        end
    end

    -- Footer.
    cy = cy + 6;
    local foot = e.external and 'Not in the bundled quest data' or ('Log %d, ID %d'):format(e.log, e.id);
    if (slot.state == 'ready' and slot.page ~= nil) then
        local src = wiki.source_by_key[slot.source or 'bg'];
        foot = ('Source: %s, "%s"  /  %s'):format(src and src.name or 'wiki', slot.page.title, foot);
    end
    cy = cy + draw_wrapped(cdl, ix, cy, foot, P.faint, F.text, T.tiny, iw);

    imgui.SetCursorScreenPos({ x, cy + 18 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

-------------------------------------------------------------------------------
-- Expansions tab.
-------------------------------------------------------------------------------
local function draw_expansions(dl, x, y, w, h)
    local ctx = ui.ctx;
    K.panel(dl, x, y, w, h, P.glass, 12);
    if (ctx == nil or ctx.expansions == nil) then return; end
    local ex = ctx.expansions;
    local changed = false;

    imgui.SetCursorScreenPos({ x, y });
    local cdl = begin_child('##qh_exp', w, h);
    local ix, iw = x + 22, w - 44;
    local cy = y + 18 - imgui.GetScrollY();

    K.text(cdl, ix, cy, 'WHICH CONTENT DOES YOUR SERVER HAVE?', P.text, F.dispb, T.h2);
    cy = cy + 26;
    cy = cy + draw_wrapped(cdl, ix, cy, 'Turn off expansions your server does not have. Their quests and missions are hidden from the Active and Search tabs. Saved per character.', P.dim, F.text, T.small, iw) + 12;

    local b1 = K.button_width('Everything', 'layer-group');
    if (K.button(cdl, '##qh_exp_all', ix, cy, b1, 30, 'Everything', P.accent, 'ghost', 'layer-group')) then
        for _, xx in ipairs(logs.expansions) do ex[xx.key] = true; end
        changed = true;
    end
    local b2 = K.button_width('Level 75 era', 'hourglass-half');
    if (K.button(cdl, '##qh_exp_75', ix + b1 + 8, cy, b2, 30, 'Level 75 era', P.gold, 'ghost', 'hourglass-half')) then
        for _, xx in ipairs(logs.expansions) do ex[xx.key] = xx.era75; end
        changed = true;
    end
    if (imgui.IsItemHovered()) then
        K.push_font(F.text, T.small);
        imgui.SetTooltip('Original game through WotG and the three add-on scenarios; no Abyssea or later.');
        imgui.PopFont();
    end
    cy = cy + 46;

    local cols = iw >= 640 and 2 or 1;
    local cw = (iw - (cols - 1) * 12) / cols;
    local ch = 58;
    for i, xx in ipairs(logs.expansions) do
        local col = (i - 1) % cols;
        local cx = ix + col * (cw + 12);
        local on = ex[xx.key] ~= false;
        imgui.SetCursorScreenPos({ cx, cy });
        local pressed, _, hv = K.hit('##qh_exp_' .. xx.key, cw, ch);
        if (pressed) then ex[xx.key] = not on; on = not on; changed = true; end
        cdl:AddRectFilled({ cx, cy }, { cx + cw, cy + ch }, u32(mix(P.card, P.card_hi, hv)), 10);
        cdl:AddRect({ cx, cy }, { cx + cw, cy + ch }, u32(on and mix(P.line, P.accent, 0.5) or P.line), 10, 0, 1);
        K.text(cdl, cx + 16, cy + 10, K.fit(xx.name, F.semi, T.body, cw - 80), on and P.text or P.dim, F.semi, T.body);
        K.text(cdl, cx + 16, cy + 33, xx.era75 and 'Level 75 era' or 'After level 75', xx.era75 and P.gold or P.faint, F.text, T.tiny);
        switch(cdl, cx + cw - 54, cy + ch / 2, on, hv);
        if (col == cols - 1 or i == #logs.expansions) then cy = cy + ch + 10; end
    end

    cy = cy + 6;
    cy = cy + draw_wrapped(cdl, ix, cy, 'City and area quests are sorted into expansions by where their NPCs are, until the wiki page is opened, which then gives the exact expansion. A few may be in the wrong group.', P.faint, F.text, T.small, iw);

    imgui.SetCursorScreenPos({ x, cy + 18 });
    imgui.Dummy({ 1, 1 });
    end_child();

    if (changed) then
        ui.exp_version = ui.exp_version + 1;
        save_settings();
    end
end

-------------------------------------------------------------------------------
-- Settings (gear).
-------------------------------------------------------------------------------
local function draw_settings(dl, x, y, w, h)
    local ctx = ui.ctx;
    K.panel(dl, x, y, w, h, P.glass, 12);
    imgui.SetCursorScreenPos({ x, y });
    local cdl = begin_child('##qh_settings', w, h);
    local ix, iw = x + 22, w - 44;
    local cy = y + 18 - imgui.GetScrollY();

    K.text(cdl, ix, cy, 'SETTINGS', P.text, F.dispb, T.h2);
    local dw = K.button_width('Done', 'check');
    if (K.button(cdl, '##qh_set_done', ix + iw - dw, cy - 4, dw, 30, 'Done', P.accent, 'solid', 'check')) then
        ui.settings_open = false;
    end
    cy = cy + 40;

    cy = K.section(cdl, ix, cy, iw, 'THEME', 'palette');
    local cur = ctx and ctx.ui_settings and ctx.ui_settings.theme or 'aurora';
    local tw, th = 150, 64;
    local cols = math.max(1, math.floor((iw + 10) / (tw + 10)));
    for i, theme in ipairs(K.THEMES) do
        local col = (i - 1) % cols;
        local tx = ix + col * (tw + 10);
        imgui.SetCursorScreenPos({ tx, cy });
        local pressed, _, hv = K.hit('##qh_theme_' .. theme.id, tw, th);
        local on = cur == theme.id;
        local pal = theme.palette;
        cdl:AddRectFilled({ tx, cy }, { tx + tw, cy + th }, u32(pal.card), 10);
        cdl:AddRectFilledMultiColor({ tx + 1, cy + 1 }, { tx + tw - 1, cy + 26 }, u32(pal.accent, 0.45), u32(pal.accent2, 0.35), u32(pal.card, 0), u32(pal.card, 0));
        cdl:AddRect({ tx, cy }, { tx + tw, cy + th }, u32(on and pal.accent or P.line, on and 1 or (0.6 + 0.4 * hv)), 10, 0, on and 2 or 1);
        for k, c in ipairs({ pal.accent, pal.accent2, pal.cyan }) do
            cdl:AddCircleFilled({ tx + 16 + (k - 1) * 16, cy + 44 }, 6, u32(c), 16);
        end
        K.text_mid(cdl, tx + 70, cy + 44, theme.name, on and P.text or P.dim, F.semi, T.small);
        if (pressed and ctx and ctx.ui_settings) then
            ctx.ui_settings.theme = theme.id;
            save_settings();
        end
        if (col == cols - 1 or i == #K.THEMES) then cy = cy + th + 10; end
    end
    cy = cy + 10;

    -- Updates.
    local up = ctx and ctx.update;
    if (up ~= nil and up.updater ~= nil) then
        local u = up.updater;
        cy = K.section(cdl, ix, cy, iw, 'UPDATES', 'rotate-right');
        local status;
        if (u.state == 'checking') then status = 'Checking tranquilxi.com...';
        elseif (u.state == 'current') then status = ('You have the latest version (%s).'):format(up.current);
        elseif (u.state == 'available') then status = ('Version %s is available (you have %s).'):format(u.latest.version, up.current);
        elseif (u.state == 'downloading') then status = ('Downloading %d of %d files...'):format(u.progress.done, u.progress.total);
        elseif (u.state == 'installing') then status = 'Installing...';
        elseif (u.state == 'done') then status = 'Installed. Reloading the addon...';
        elseif (u.state == 'error') then status = 'Update check failed: ' .. tostring(u.error);
        else status = ('Installed version %s. Not checked yet.'):format(up.current); end
        cy = cy + draw_wrapped(cdl, ix, cy, status, u.state == 'error' and P.warn or (u.state == 'available' and P.ok or P.text), F.semi, T.small, iw) + 8;
        local bx2 = ix;
        local cw = K.button_width('Check now', 'magnifying-glass');
        if (K.button(cdl, '##qh_upd_check', bx2, cy, cw, 30, 'Check now', P.accent, 'ghost', 'magnifying-glass')) then up.check(); end
        bx2 = bx2 + cw + 8;
        if (u.state == 'available') then
            local iw2 = K.button_width('Install update', 'rotate-right');
            if (K.button(cdl, '##qh_upd_install', bx2, cy, iw2, 30, 'Install update', P.ok, 'solid', 'rotate-right')) then up.install(); end
        end
        cy = cy + 40;
        local us = ctx.ui_settings;
        if (us ~= nil) then
            local on = us.auto_update_check ~= false;
            imgui.SetCursorScreenPos({ ix, cy });
            local pressed, _, hv = K.hit('##qh_upd_auto', iw, 26);
            if (pressed) then us.auto_update_check = not on; on = not on; save_settings(); end
            switch(cdl, ix, cy + 13, on, hv);
            K.text_mid(cdl, ix + 48, cy + 13, 'Check for updates when the addon loads and every 6 hours', mix(P.dim, P.text, hv), F.text, T.small);
            cy = cy + 36;
        end
        cy = cy + 6;
    end

    cy = K.section(cdl, ix, cy, iw, 'ABOUT', 'circle-info');
    local about = {
        ('QuestHelper %s. Reads your quest and mission log from the game and shows walkthroughs from BG Wiki, falling back to FFXIclopedia.'):format(addon and addon.version or ''),
        'The game does not tell the client which step of a quest you are on, so the current step is a guess from the key items and items you own. Click a step to set it yourself.',
        'Commands: /qh, /qh search <text>, /qh status, /qh update, /qh version, /qh wikiclear.',
        'Fonts: Inter and Rajdhani, SIL Open Font License 1.1. Look inspired by the CatsEyeXI VanaCore Auction House.',
    };
    for _, line in ipairs(about) do
        cy = cy + draw_wrapped(cdl, ix, cy, line, P.dim, F.text, T.small, iw) + 8;
    end
    if (not F.has_icons) then
        cy = cy + draw_wrapped(cdl, ix, cy, 'Icons are off: the default font has no Font Awesome glyphs.', P.faint, F.text, T.tiny, iw) + 8;
    end

    imgui.SetCursorScreenPos({ x, cy + 18 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

-------------------------------------------------------------------------------
-- Public API.
-------------------------------------------------------------------------------
-- Minimized: the window is replaced by a small "QH" pill; state kept in the settings.
function ui.is_minimized()
    local us = ui.ctx and ui.ctx.ui_settings;
    return us ~= nil and us.minimized == true;
end

function ui.set_minimized(v)
    local us = ui.ctx and ui.ctx.ui_settings;
    if (us == nil or (us.minimized == true) == v) then return; end
    us.minimized = v;
    save_settings();
end

function ui.toggle()
    if (ui.is_open[1] and ui.is_minimized()) then
        ui.set_minimized(false);
    else
        ui.is_open[1] = not ui.is_open[1];
    end
end
function ui.show() ui.is_open[1] = true; ui.set_minimized(false); end
function ui.hide() ui.is_open[1] = false; end

function ui.open_search(text)
    ui.is_open[1] = true;
    ui.search.buffer[1] = text or '';
    ui.search.last = nil;
    ui.focus_search = true;
    ui.tab = 'search';
    ui.settings_open = false;
    ui.set_minimized(false);
end

--[[
* The minimized pill: a small window of its own. Click to restore, drag to move.
* Its position is kept in the settings (pill = { x, y }).
--]]
local PILL_W, PILL_H, PILL_M = 64, 34, 10;
local pill_drag = nil;

local function draw_pill()
    local us = ui.ctx and ui.ctx.ui_settings or {};
    us.pill = us.pill or { x = 24, y = 220 };
    local pos = us.pill;
    imgui.SetNextWindowPos({ pos.x - PILL_M, pos.y - PILL_M }, ImGuiCond_Always);
    imgui.SetNextWindowSize({ PILL_W + PILL_M * 2, PILL_H + PILL_M * 2 }, ImGuiCond_Always);
    local flags = bit.bor(ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_NoResize, ImGuiWindowFlags_NoScrollbar,
        ImGuiWindowFlags_NoScrollWithMouse, ImGuiWindowFlags_NoCollapse, ImGuiWindowFlags_NoBackground,
        ImGuiWindowFlags_NoSavedSettings or 0);
    K.push_style();
    if (imgui.Begin('QuestHelper##qh_pill', nil, flags)) then
        local dl = imgui.GetWindowDrawList();
        local x, y = pos.x, pos.y;
        K.push_font(F.text, T.body);
        local ok, err = pcall(function ()
            imgui.SetCursorScreenPos({ x, y });
            local pressed, hovered, hv = K.hit('##qh_pill_btn', PILL_W, PILL_H);
            local mx, my = imgui.GetMousePos();
            if (imgui.IsItemActive()) then
                if (pill_drag == nil) then
                    pill_drag = { mx = mx, my = my, x = pos.x, y = pos.y, moved = false };
                end
                local dx, dy = mx - pill_drag.mx, my - pill_drag.my;
                if (math.abs(dx) + math.abs(dy) > 4) then pill_drag.moved = true; end
                if (pill_drag.moved) then
                    pos.x, pos.y = math.floor(pill_drag.x + dx), math.floor(pill_drag.y + dy);
                end
            elseif (pill_drag ~= nil) then
                if (pill_drag.moved) then save_settings(); end
            end
            local dragged = pill_drag ~= nil and pill_drag.moved;
            if (not imgui.IsItemActive()) then pill_drag = nil; end
            if (pressed and not dragged) then ui.set_minimized(false); end

            K.shadow(dl, x, y, PILL_W, PILL_H, PILL_H / 2, 1);
            dl:AddRectFilled({ x, y }, { x + PILL_W, y + PILL_H }, u32(mix(P.glass, P.card_hi, hv)), PILL_H / 2);
            dl:AddRectFilledMultiColor({ x + PILL_H / 2, y }, { x + PILL_W - PILL_H / 2, y + PILL_H / 2 },
                u32(P.accent, 0.22), u32(P.accent2, 0.18), u32(P.accent2, 0), u32(P.accent, 0));
            dl:AddRect({ x, y }, { x + PILL_W, y + PILL_H }, u32(mix(P.line, P.accent, 0.4 + 0.6 * hv)), PILL_H / 2, 0, 1.5);
            local tw, th = K.measure('QH', F.dispb, T.h1);
            K.gradient_text(dl, x + (PILL_W - tw) / 2, y + (PILL_H - th) / 2, 'QH', P.gold, P.accent2, F.dispb, T.h1);
            if (hovered and not dragged) then
                K.push_font(F.text, T.small);
                imgui.SetTooltip('QuestHelper: click to open, drag to move');
                imgui.PopFont();
            end
        end);
        imgui.PopFont();
        if (not ok) then
            local msg = tostring(err);
            if (not ui.errors[msg]) then
                ui.errors[msg] = true;
                print('[QuestHelper] pill error: ' .. msg);
            end
        end
    end
    imgui.End();
    K.pop_style();
end

-------------------------------------------------------------------------------
-- Records of Eminence tab.
-------------------------------------------------------------------------------
local ROE_STATUS = {
    { 'current', 'In progress' }, { 'complete', 'Completed' }, { 'open', 'Not started' }, { 'any', 'All records' },
};

local function roe_state()
    return ui.ctx and ui.ctx.roe_state or roe.new_state();
end

local function item_name(id)
    local ok, name = pcall(function ()
        local it = AshitaCore:GetResourceManager():GetItemById(id);
        return it and it.Name and it.Name[1];
    end);
    if (ok and type(name) == 'string' and name ~= '') then return name; end
    return nil;
end

local function roe_look(rs, r)
    local s = roe.status(rs, r.id);
    if (s == 'current') then
        if ((rs.progress[r.id] or 0) >= (r.goal or 1)) then return 'CLAIM', P.ok; end
        return 'IN PROGRESS', P.gold;
    end
    if (s == 'complete') then return 'DONE', P.ok; end
    return 'NOT STARTED', P.faint;
end

local function roe_flag_text(r)
    local f = r.flags_set or {};
    if (f.timed) then return 'Timed'; end
    if (f.daily) then return 'Daily'; end
    if (f.weekly) then return 'Weekly'; end
    if (f.monthly) then return 'Monthly'; end
    if (f.unity) then return 'Unity'; end
    if (f['repeat']) then return 'Repeatable'; end
    return nil;
end

local function draw_sidebar_roe(dl, x, y, w, h, rs)
    local st = ui.roe;
    K.panel(dl, x, y, w, h, P.glass, 12);
    imgui.SetCursorScreenPos({ x, y });
    local cdl = begin_child('##qh_side_roe', w, h);
    local cy = y + 10 - imgui.GetScrollY();
    local rx, rw = x + 8, w - 16;
    local counts = { current = #rs.active, complete = 0 };
    for id in pairs(rs.complete) do if (roe.by_id[id]) then counts.complete = counts.complete + 1; end end
    counts.any = #roe.records;
    counts.open = math.max(0, counts.any - counts.complete);

    cy = K.section(cdl, x + 12, cy, w - 24, 'SHOW', 'flag');
    for _, s in ipairs(ROE_STATUS) do
        if (side_row(cdl, '##qh_roe_st_' .. s[1], rx, cy, rw, s[2], st.status == s[1], counts[s[1]])) then
            st.status = s[1];
        end
        cy = cy + 30;
    end
    cy = cy + 6;
    cy = K.section(cdl, x + 12, cy, w - 24, 'SLOTS', 'list-check');
    local used = roe.slots_used(rs);
    K.text(cdl, x + 14, cy, ('%d / %d in use'):format(used, roe.MAX_ACTIVE), used >= roe.MAX_ACTIVE and P.warn or P.text, F.semi, T.small);
    cy = cy + 22;
    local bw = w - 28;
    cdl:AddRectFilled({ x + 14, cy }, { x + 14 + bw, cy + 6 }, u32(P.well), 3);
    cdl:AddRectFilledMultiColor({ x + 14, cy }, { x + 14 + math.max(3, bw * used / roe.MAX_ACTIVE), cy + 6 },
        u32(P.gold), u32(P.accent2), u32(P.accent2), u32(P.gold));
    cy = cy + 14;
    cy = cy + draw_wrapped(cdl, x + 14, cy, 'Pick a record and use Take or Drop on its card.', P.faint, F.text, T.tiny, w - 28) + 10;

    cy = K.section(cdl, x + 12, cy, w - 24, 'TOTALS', 'star');
    -- Ask the server for currencies once each time the tab is opened (at most every 5 minutes);
    -- some servers print a chat line for every request.
    if (ui.tab == 'roe' and not ui.roe.asked) then
        roe.request_currencies();
        ui.roe.asked = true;
    end
    local function stat(label, value)
        local v = value ~= nil and tostring(value) or '?';
        K.text(cdl, x + 14, cy, label, P.dim, F.text, T.small);
        local vw = K.measure(v, F.semi, T.small);
        K.text(cdl, x + w - 14 - vw, cy, v, value ~= nil and P.gold or P.faint, F.semi, T.small);
        cy = cy + 22;
    end
    stat('Sparks', rs.sparks);
    stat('Unity Accolades', rs.accolades);
    stat('Deeds', rs.deeds);
    stat('Number Completed', next(rs.pages) ~= nil and roe.completed_count(rs) or nil);
    if (rs.accolades == nil) then
        cy = cy + draw_wrapped(cdl, x + 14, cy, 'Accolades show once the server sends your currencies (asked for automatically).', P.faint, F.text, T.tiny, w - 28) + 4;
    end
    imgui.SetCursorScreenPos({ x, cy + 6 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

local function roe_items(rs)
    local st = ui.roe;
    local list, total = roe.search(rs, { query = st.buffer[1], status = st.status, limit = 400 });
    local items = {};
    for _, r in ipairs(list) do
        local it = { r = r, status = { roe_look(rs, r) } };
        local p = rs.progress[r.id];
        if (p ~= nil and (r.goal or 1) > 1) then
            it.frac = math.min(1, p / r.goal);
            it.sub = ('%d / %d  /  %s'):format(p, r.goal, r.cat);
        else
            local f = roe_flag_text(r);
            it.sub = f and (f .. '  /  ' .. r.cat) or r.cat;
        end
        items[#items + 1] = it;
    end
    local caption = ('%d record%s'):format(total, total == 1 and '' or 's');
    if (total > #list) then caption = caption .. (' (showing %d)'):format(#list); end
    return items, caption;
end

local function draw_roe_details(dl, rs, x, y, w, h)
    K.panel(dl, x, y, w, h, P.card, 12);
    local r = ui.roe.selected;
    if (r == nil) then
        K.icon(dl, x + w / 2, y + h / 2 - 30, 'star', P.faint, T.title);
        local msg = 'Select a record to see its progress and rewards.';
        local mw = K.measure(msg, F.text, T.small);
        K.text(dl, x + (w - math.min(mw, w - 40)) / 2, y + h / 2, K.fit(msg, F.text, T.small, w - 40), P.faint, F.text, T.small);
        return;
    end
    imgui.SetCursorScreenPos({ x + 1, y + 1 });
    local cdl = begin_child('##qh_roe_detail', w - 2, h - 2);
    local ix, iw = x + 22, w - 52;
    local cy = y + 18 - imgui.GetScrollY();

    K.text(cdl, ix, cy, K.fit(('RECORD OF EMINENCE  /  ' .. r.cat):upper(), F.disp, T.small, iw), P.accent2, F.disp, T.small);
    cy = cy + 20;
    cy = cy + draw_wrapped(cdl, ix, cy, r.name, P.text, F.dispb, T.h1, iw) + 8;

    local px = ix;
    local function add_pill(label, bg, fg)
        local pw = K.pill(nil, 0, 0, label, bg, fg);
        if (px + pw > ix + iw) then px = ix; cy = cy + 26; end
        K.pill(cdl, px, cy, label, bg, fg);
        px = px + pw + 6;
    end
    local label, col = roe_look(rs, r);
    add_pill(label, mix(P.card_hi, col, 0.25), col);
    local f = roe_flag_text(r);
    if (f) then add_pill(f:upper(), mix(P.card_hi, P.cyan, 0.2), P.cyan); end
    if (r.flags_set and r.flags_set.retro) then add_pill('RETROACTIVE', mix(P.card_hi, P.accent, 0.2), P.accent); end
    cy = cy + 32;

    -- Progress.
    cy = K.section(cdl, ix, cy, iw, 'PROGRESS', 'list-check');
    local p = rs.progress[r.id];
    local goal = r.goal or 1;
    if (p ~= nil) then
        local frac = math.min(1, p / goal);
        cdl:AddRectFilled({ ix, cy }, { ix + iw, cy + 10 }, u32(P.well), 5);
        cdl:AddRectFilledMultiColor({ ix, cy }, { ix + math.max(10, iw * frac), cy + 10 }, u32(P.gold), u32(P.accent2), u32(P.accent2), u32(P.gold));
        cy = cy + 16;
        local line = ('%d / %d'):format(p, goal);
        if (p >= goal) then line = line .. '  /  complete: claim the reward in the RoE menu'; end
        cy = cy + draw_wrapped(cdl, ix, cy, line, p >= goal and P.ok or P.text, F.semi, T.small, iw) + 10;
    elseif (rs.complete[r.id]) then
        cy = cy + draw_wrapped(cdl, ix, cy, (f and 'Completed (you can take it again).' or 'Completed.'), P.ok, F.semi, T.small, iw) + 10;
    else
        local need = goal > 1 and (' Goal: %d.'):format(goal) or '';
        cy = cy + draw_wrapped(cdl, ix, cy, 'Not in your active records.' .. need .. ' Take it from the Records of Eminence menu to start tracking.', P.dim, F.text, T.small, iw) + 10;
    end

    -- Reward.
    local reward = roe.reward_text(r, item_name);
    if (reward ~= '') then
        cy = K.section(cdl, ix, cy, iw, 'REWARD', 'star');
        cy = cy + draw_wrapped(cdl, ix, cy, reward, P.text, F.text, T.small, iw) + 10;
    end
    if (r.zones and #r.zones > 0) then
        cy = K.section(cdl, ix, cy, iw, 'WHERE', 'location-dot');
        cy = cy + draw_wrapped(cdl, ix, cy, table.concat(r.zones, ', '), P.text, F.text, T.small, iw) + 10;
    end

    -- Take / drop: sent to the server as the RoE menu would (packets 0x10C / 0x10D).
    local st = ui.roe;
    local bx = ix;
    local function say(text, color) st.message = { text, color }; st.message_for = r.id; end
    if (st.pending ~= nil and st.pending.id == r.id) then
        if (os.clock() - st.pending.at > 5) then
            say('The server did not answer. It may not allow this record.', P.warn);
            st.pending = nil;
        elseif ((st.pending.kind == 'take') == (rs.progress[r.id] ~= nil)) then
            say(st.pending.kind == 'take' and 'Record taken.' or 'Record dropped.', P.ok);
            st.pending = nil;
        end
    end
    if (rs.progress[r.id] ~= nil) then
        local timed = false;
        for _, a in ipairs(rs.active) do if (a.id == r.id and a.timed) then timed = true; end end
        if (not timed) then
            local armed = st.confirm_drop == r.id;
            local label = armed and 'Click again to drop (progress is lost)' or 'Drop record';
            local bw = K.button_width(label, 'xmark');
            if (K.button(cdl, '##qh_roe_drop', bx, cy, bw, 30, label, P.danger, armed and 'solid' or 'ghost', 'xmark')) then
                if (armed) then
                    st.confirm_drop = nil;
                    local ok = roe.drop(r.id);
                    st.pending = ok and { id = r.id, kind = 'drop', at = os.clock() } or nil;
                    if (ok) then say('Dropping...', P.dim); else say('Could not send the request to the server.', P.danger); end
                else
                    st.confirm_drop = r.id;
                end
            end
            bx = bx + bw + 8;
        end
    else
        local ok, why = roe.can_take(rs, r);
        if (ok) then
            local bw = K.button_width('Take record', 'check');
            if (K.button(cdl, '##qh_roe_take', bx, cy, bw, 30, 'Take record', P.ok, 'solid', 'check')) then
                local sent = roe.take(r.id);
                st.pending = sent and { id = r.id, kind = 'take', at = os.clock() } or nil;
                if (sent) then say('Taking...', P.dim); else say('Could not send the request to the server.', P.danger); end
            end
            bx = bx + bw + 8;
        end
    end
    if (st.confirm_drop ~= nil and st.confirm_drop ~= r.id) then st.confirm_drop = nil; end
    local b1 = K.button_width('Search the wiki', 'arrow-up-right-from-square');
    if (K.button(cdl, '##qh_roe_wiki', bx, cy, b1, 30, 'Search the wiki', P.accent, 'ghost', 'arrow-up-right-from-square')) then
        local q = r.name:gsub('[^%w ]', ''):gsub(' ', '+');
        ashita.misc.open_url('https://www.bg-wiki.com/index.php?search=' .. q);
    end
    cy = cy + 40;
    if (rs.progress[r.id] == nil) then
        local ok, why = roe.can_take(rs, r);
        if (not ok) then
            cy = cy + draw_wrapped(cdl, ix, cy, 'Cannot take: ' .. why .. '.', P.faint, F.text, T.small, iw) + 6;
        end
    end
    if (st.message ~= nil and st.message_for == r.id) then
        cy = cy + draw_wrapped(cdl, ix, cy, st.message[1], st.message[2], F.semi, T.small, iw) + 6;
    end
    cy = cy + 4;
    cy = cy + draw_wrapped(cdl, ix, cy, ('Record %d. Names and rewards are from the LandSandBoat server data; your server may differ.'):format(r.id), P.faint, F.text, T.tiny, iw);

    imgui.SetCursorScreenPos({ x, cy + 18 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

-------------------------------------------------------------------------------
-- Rhapsodies of Vana'diel tab.
-------------------------------------------------------------------------------
local ROV_SHOW = { { 'todo', 'Still to do' }, { 'all', 'Whole story' }, { 'done', 'Done' } };

-- Where the character is in the RoV story.
local function rov_progress(state)
    local p = { list = database.rov, done = 0, current = nil, known = false, chapters = {} };
    local m = state.missions[13];
    p.known = m ~= nil and m.progress == true and m.current ~= nil;
    for _, e in ipairs(p.list) do
        local c = p.chapters[e.rov.chapter] or { total = 0, done = 0 };
        p.chapters[e.rov.chapter] = c;
        c.total = c.total + 1;
        local s = status_of(state, e);
        if (s == 'current') then
            p.current = e;
        elseif (s == 'complete') then
            p.done = p.done + 1;
            c.done = c.done + 1;
        end
    end
    p.finished = p.known and p.current == nil and p.done == #p.list and #p.list > 0;
    return p;
end

local function draw_sidebar_rov(dl, x, y, w, h, state, p)
    local st = ui.rov;
    K.panel(dl, x, y, w, h, P.glass, 12);
    imgui.SetCursorScreenPos({ x, y });
    local cdl = begin_child('##qh_side_rov', w, h);
    local cy = y + 10 - imgui.GetScrollY();
    local rx, rw = x + 8, w - 16;
    local total = #p.list;

    cy = K.section(cdl, x + 12, cy, w - 24, 'PROGRESS', 'crown');
    local now;
    if (not p.known) then
        now = 'Not started';
    elseif (p.finished) then
        now = 'Story complete';
    elseif (p.current ~= nil) then
        now = 'Now on ' .. p.current.rov.num;
    else
        now = 'Not started';
    end
    K.text(cdl, x + 14, cy, now, p.current and P.gold or P.text, F.semi, T.small);
    cy = cy + 22;
    if (p.current ~= nil) then
        cy = cy + draw_wrapped(cdl, x + 14, cy, p.current.name, P.dim, F.text, T.tiny, w - 28) + 6;
    end
    local bw = w - 28;
    local frac = total > 0 and p.done / total or 0;
    cdl:AddRectFilled({ x + 14, cy }, { x + 14 + bw, cy + 6 }, u32(P.well), 3);
    cdl:AddRectFilledMultiColor({ x + 14, cy }, { x + 14 + math.max(3, bw * frac), cy + 6 },
        u32(P.gold), u32(P.accent2), u32(P.accent2), u32(P.gold));
    cy = cy + 12;
    K.text(cdl, x + 14, cy, ('%d of %d done'):format(p.done, total), P.faint, F.text, T.tiny);
    cy = cy + 20;
    if (p.current ~= nil) then
        local bwid = K.button_width('Show current', 'circle-dot');
        if (K.button(cdl, '##qh_rov_cur', x + 14, cy, math.min(bwid, w - 28), 28, 'Show current', P.accent, 'ghost', 'circle-dot')) then
            ui.selected = p.current;
            st.show, st.chapter = 'todo', 0;
        end
        cy = cy + 38;
    end

    cy = K.section(cdl, x + 12, cy, w - 24, 'SHOW', 'flag');
    local counts = { all = total, done = p.done, todo = total - p.done };
    for _, s in ipairs(ROV_SHOW) do
        if (side_row(cdl, '##qh_rov_s_' .. s[1], rx, cy, rw, s[2], st.show == s[1], counts[s[1]])) then st.show = s[1]; end
        cy = cy + 30;
    end
    cy = cy + 6;
    cy = K.section(cdl, x + 12, cy, w - 24, 'CHAPTERS', 'book-open');
    if (side_row(cdl, '##qh_rov_c0', rx, cy, rw, 'All chapters', st.chapter == 0)) then st.chapter = 0; end
    cy = cy + 30;
    for n = 1, 3 do
        local c = p.chapters[n];
        if (c ~= nil) then
            local name = ('%d. %s'):format(n, database.rov_chapters[n] or ('Chapter ' .. n));
            if (side_row(cdl, '##qh_rov_c' .. n, rx, cy, rw, name, st.chapter == n, ('%d/%d'):format(c.done, c.total))) then
                st.chapter = n;
            end
            cy = cy + 30;
        end
    end
    imgui.SetCursorScreenPos({ x, cy + 6 });
    imgui.Dummy({ 1, 1 });
    end_child();
end

local function rov_items(state)
    local st = ui.rov;
    local items, n, last = {}, 0, nil;
    for _, e in ipairs(database.rov) do
        local r = e.rov;
        local s = status_of(state, e);
        local keep = (st.show == 'all') or (st.show == 'done' and s == 'complete') or (st.show == 'todo' and s ~= 'complete');
        if (keep and (st.chapter == 0 or st.chapter == r.chapter)) then
            if (r.chapter ~= last) then
                items[#items + 1] = { header = ('CHAPTER %d  /  %s'):format(r.chapter, (database.rov_chapters[r.chapter] or ''):upper()) };
                last = r.chapter;
            end
            local sub, col = r.type, P.faint;
            if (r.needs ~= nil and s ~= 'complete') then
                sub, col = 'Needs first: ' .. r.needs, P.warn;
            elseif (r.reward ~= nil) then
                sub = r.type .. '  /  ' .. r.reward;
            end
            items[#items + 1] = { e = e, sub = sub, sub_color = col };
            n = n + 1;
        end
    end
    return items, ('%d mission%s'):format(n, n == 1 and '' or 's');
end

local function draw_window(dl, state, x, y, w, h)
    if (ui.tab ~= 'roe' or ui.settings_open) then ui.roe.asked = false; end
    K.shadow(dl, x + 6, y + 6, w - 12, h - 12, 16, 1.2);
    K.panel(dl, x, y, w, h, P.bg, 16, P.line, 0.97);

    local rows = active_rows(state);
    local rs = roe_state();
    local rp = rov_progress(state);
    local counts = { total = #rows, quests = 0, missions = 0, roe = #rs.active,
        rov = rp.current and rp.current.rov.num or (rp.finished and 'DONE' or nil) };
    for _, r in ipairs(rows) do
        if (r.group == 'missions') then counts.missions = counts.missions + 1; else counts.quests = counts.quests + 1; end
    end

    draw_header(dl, state, x, y, w, counts);
    draw_tabs(dl, x, y + HEADER_H + 2, w, counts);

    local by = y + HEADER_H + TAB_H + 10;
    local bh = y + h - PAD - by;
    local bx, bw = x + PAD, w - PAD * 2;

    if (ui.settings_open) then
        draw_settings(dl, bx, by, bw, bh);
        return;
    end
    if (ui.tab == 'expansions') then
        draw_expansions(dl, bx, by, bw, bh);
        return;
    end

    local side_w = 196;
    local rest = bw - side_w - 20;
    local list_w = math.floor(math.max(280, rest * 0.42));
    local detail_w = rest - list_w;
    local lx = bx + side_w + 10;
    local dx = lx + list_w + 10;

    if (ui.tab == 'roe') then
        draw_sidebar_roe(dl, bx, by, side_w, bh, rs);
        local items, caption = roe_items(rs);
        local empty;
        if (not roe.has_data(rs)) then
            empty = 'No Records of Eminence data yet. The server sends your records when you log in, so log out and back in once with the addon loaded. If nothing shows after that, this server may have Records of Eminence turned off.';
        elseif (ui.roe.status == 'current') then
            empty = 'No records in progress. Take some from the Records of Eminence menu in game.';
        else
            empty = 'No matching records.';
        end
        draw_list(dl, state, lx, by, list_w, bh, items, caption:upper(), empty);
        draw_roe_details(dl, rs, dx, by, detail_w, bh);
        return;
    end

    if (ui.tab == 'rov') then
        if (not ui.rov.picked or ui.selected == nil or ui.selected.rov == nil) then
            ui.selected = rp.current or database.rov[1];
            ui.rov.picked = true;
        end
        draw_sidebar_rov(dl, bx, by, side_w, bh, state, rp);
        local items, caption = rov_items(state);
        local empty;
        if (#database.rov == 0) then
            empty = 'The Rhapsodies of Vana\'diel mission list is missing (data/rov.lua).';
        elseif (ui.rov.show == 'done') then
            empty = rp.known and 'No Rhapsodies of Vana\'diel missions done yet.'
                or 'No mission data yet. The game sends your mission log when you log in or change zones, so zone once with the addon loaded.';
        else
            empty = 'Every mission here is done.';
        end
        draw_list(dl, state, lx, by, list_w, bh, items, caption:upper(), empty);
        draw_details(dl, state, dx, by, detail_w, bh);
        return;
    end

    if (ui.tab == 'active') then
        local shown, exp_counts = rows_in_expansion(rows);
        draw_sidebar_active(dl, bx, by, side_w, bh, shown, exp_counts);
        local items = active_items(state, shown);
        local n = 0;
        for _, it in ipairs(items) do if (it.e ~= nil or it.unknown ~= nil) then n = n + 1; end end
        local caption = ui.group == 'all' and ('%d active'):format(n) or ('%s  /  %d'):format(group_name(ui.group), n);
        local empty = (#rows > 0 and ui.exp ~= nil) and 'Nothing active in this expansion.'
            or questlog.has_data(state)
            and 'Nothing active. Accept a quest in game, or check the Expansions tab if you expected something here.'
            or 'No quest log data yet. The game sends your quest and mission log when you log in or change zones, so zone once with the addon loaded. After that it is cached per character.';
        draw_list(dl, state, lx, by, list_w, bh, items, caption:upper(), empty);
    else
        draw_sidebar_search(dl, bx, by, side_w, bh);
        local items, caption = search_items(state);
        draw_list(dl, state, lx, by, list_w, bh, items, caption:upper(), 'No matches. Try fewer words, or another expansion, log or status.');
    end
    draw_details(dl, state, dx, by, detail_w, bh);
end

--[[
* Renders the window. Call every frame from d3d_present.
*
* @param {table} state - The questlog state.
* @param {table} window - Window settings { width, height }; updated with the current size.
* @param {table} ctx - { progress, save_progress, owns, http, json, expansions, save_settings, ui_settings, addon_path }.
--]]
function ui.render(state, window, ctx)
    ui.ctx = ctx;
    if (not ui.is_open[1]) then
        ui.last_clock = nil;
        return;
    end

    local now = os.clock();
    local dt = ui.last_clock and math.max(0.001, math.min(0.1, now - ui.last_clock)) or 0.016;
    ui.last_clock = now;
    ui.t = ui.t + dt;
    K.dt = dt;

    if (not F.loaded) then
        K.load_fonts(ctx and ctx.addon_path);
        return; -- the fonts are ready from the next frame
    end
    K.apply_theme(ctx and ctx.ui_settings and ctx.ui_settings.theme or 'aurora');

    if (ui.is_minimized()) then
        draw_pill();
        return;
    end

    imgui.SetNextWindowSize({ window.width, window.height }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSizeConstraints({ 900, 560 }, { 4096, 4096 });
    K.push_style();
    local flags = bit.bor(ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoScrollWithMouse,
        ImGuiWindowFlags_NoCollapse, ImGuiWindowFlags_NoBackground);
    if (imgui.Begin('QuestHelper##qh_main', ui.is_open, flags)) then
        local x, y = imgui.GetWindowPos();
        local w, h = imgui.GetWindowSize();
        local dl = imgui.GetWindowDrawList();
        child_depth = 0;
        K.push_font(F.text, T.body);
        local ok, err = pcall(draw_window, dl, state, x, y, w, h);
        while (child_depth > 0) do end_child(); end
        imgui.PopFont();
        if (not ok) then
            local msg = tostring(err);
            if (not ui.errors[msg]) then
                ui.errors[msg] = true;
                print('[QuestHelper] window error: ' .. msg);
            end
        end
        window.width, window.height = math.floor(w), math.floor(h);
    end
    imgui.End();
    K.pop_style();
end

return ui;
