--[[
* Offline smoke test for the window: runs every tab and the settings page against a stub
* ImGui, checking that drawing raises no errors and that Begin/End, BeginChild/EndChild,
* PushFont/PopFont and the style stacks stay balanced.
*     luajit tests/test_ui.lua
--]]
package.path = './questhelper/?.lua;' .. package.path;

local failures = 0;
local function check(cond, what)
    if (not cond) then failures = failures + 1; print('FAIL: ' .. what); else print('ok   ' .. what); end
end

-- Stub ImGui ------------------------------------------------------------------
local stacks = { font = 0, color = 0, var = 0, child = 0, window = 0, tip = 0 };
tips = 0;
hover_next = false;
local calls = { text = 0 };
local dl = setmetatable({}, { __index = function (_, k)
    return function (self, ...)
        if (k == 'AddText') then
            calls.text = calls.text + 1;
            local args = { ... };
            assert(type(args[1]) ~= 'nil', 'AddText without a font');
            assert(type(args[3]) == 'table' and type(args[3][1]) == 'number', 'AddText bad pos');
            assert(type(args[5]) == 'string', 'AddText text must be a string');
        end
    end;
end });
local font = { IsGlyphInFont = function () return true; end };
local pressed = {};
active_now = false;
mouse = { 0, 0 };
local imgui = setmetatable({
    GetFont = function () return font; end,
    AddFontFromFileTTF = function () return font; end,
    PushFont = function (f, size) assert(f ~= nil and type(size) == 'number', 'PushFont args'); stacks.font = stacks.font + 1; end,
    PopFont = function () stacks.font = stacks.font - 1; end,
    PushStyleColor = function () stacks.color = stacks.color + 1; end,
    PopStyleColor = function (n) stacks.color = stacks.color - (n or 1); end,
    PushStyleVar = function () stacks.var = stacks.var + 1; end,
    PopStyleVar = function (n) stacks.var = stacks.var - (n or 1); end,
    Begin = function () stacks.window = stacks.window + 1; return true; end,
    End = function () stacks.window = stacks.window - 1; end,
    BeginChild = function () stacks.child = stacks.child + 1; return true; end,
    EndChild = function () stacks.child = stacks.child - 1; end,
    CalcTextSize = function (s) return #s * 7, 16; end,
    GetWindowPos = function () return 100, 80; end,
    GetWindowSize = function () return 1120, 660; end,
    GetWindowDrawList = function () return dl; end,
    GetScrollY = function () return 0; end,
    InvisibleButton = function (key) return pressed[key] == true; end,
    IsItemHovered = function () return hover_next; end,
    BeginTooltip = function () stacks.tip = stacks.tip + 1; tips = tips + 1; end,
    EndTooltip = function () stacks.tip = stacks.tip - 1; end,
    GetCursorScreenPos = function () return 0, 0; end,
    InputTextWithHint = function () return false; end,
    IsItemActive = function () return active_now; end,
    GetMousePos = function () return mouse[1], mouse[2]; end,
}, { __index = function () return function () end; end });
package.loaded['imgui'] = imgui;

-- Ashita globals the window touches.
for _, n in ipairs({ 'ImGuiCol_Text', 'ImGuiCol_TextDisabled', 'ImGuiCol_WindowBg', 'ImGuiCol_ChildBg', 'ImGuiCol_PopupBg',
    'ImGuiCol_Border', 'ImGuiCol_FrameBg', 'ImGuiCol_FrameBgHovered', 'ImGuiCol_FrameBgActive', 'ImGuiCol_ScrollbarBg',
    'ImGuiCol_ScrollbarGrab', 'ImGuiCol_ScrollbarGrabHovered', 'ImGuiCol_ScrollbarGrabActive', 'ImGuiCol_CheckMark',
    'ImGuiCol_Button', 'ImGuiCol_ButtonHovered', 'ImGuiCol_ButtonActive', 'ImGuiCol_Header', 'ImGuiCol_HeaderHovered',
    'ImGuiCol_HeaderActive', 'ImGuiCol_Separator', 'ImGuiCol_ResizeGrip', 'ImGuiCol_ResizeGripHovered',
    'ImGuiCol_ResizeGripActive', 'ImGuiCol_TextSelectedBg', 'ImGuiStyleVar_WindowPadding', 'ImGuiStyleVar_WindowRounding',
    'ImGuiStyleVar_WindowBorderSize', 'ImGuiStyleVar_ChildRounding', 'ImGuiStyleVar_PopupRounding', 'ImGuiStyleVar_FramePadding',
    'ImGuiStyleVar_FrameRounding', 'ImGuiStyleVar_ItemSpacing', 'ImGuiStyleVar_ScrollbarSize', 'ImGuiStyleVar_ScrollbarRounding',
    'ImGuiStyleVar_GrabRounding', 'ImGuiCond_FirstUseEver', 'ImGuiWindowFlags_NoTitleBar', 'ImGuiWindowFlags_NoScrollbar',
    'ImGuiWindowFlags_NoScrollWithMouse', 'ImGuiWindowFlags_NoCollapse', 'ImGuiWindowFlags_NoBackground', 'ImGuiWindowFlags_NoResize', 'ImGuiCond_Always' }) do
    _G[n] = 1;
end
sent_packets = {};
AshitaCore = setmetatable({
    GetPacketManager = function () return { AddOutgoingPacket = function (_, id, data) if (id == 0x10F) then currency_requests = (currency_requests or 0) + 1; else sent_packets[#sent_packets + 1] = { id = id, data = data }; end end }; end,
}, { __index = function () return function () error('no AshitaCore offline'); end; end });
ashita = { misc = { open_url = function () end } };
addon = { version = 'test' };
local printed = {};
local real_print = print;
print = function (s) printed[#printed + 1] = tostring(s); real_print(s); end

-- Data -------------------------------------------------------------------------
local questlog = require('lib.questlog');
local database = require('lib.database');
local wiki     = require('lib.wiki');
local ui       = require('lib.ui');
database.load();

local state = questlog.new_state();
-- One active San d'Oria quest and a current nation mission.
local e = database.search('', { kind = 'q', log = 0, limit = 1 })[1];
state.quests[0].current[e.id] = true;
state.missions[0].current = 1;
state.ports[0x50] = true;

local fixture = table.concat({
    '{{Quest Header', '|Start=[[Some Npc]] - [[Southern San d\'Oria]] (F-8)', '|Reward=[[Bronze Cap]]', '|Next=Zilart Mission 3{{!}}Kazham\'s Chieftainess', '|Previous=Nowhere Quest', '}}',
    '==Walkthrough==', '*Talk to [[Some Npc]] on Map 2 (F-8) to receive a [[Clay Jar]].', '**Sub note.', '*Trade the jar to the guard.',
    '== Notes ==', 'A note.',
}, '\n');
wiki.pages[wiki.title_for(e)] = { state = 'ready', page = wiki.parse(e.name, fixture), source = 'bg' };

local settings = { theme = 'aurora', expansions = {} };
local progress = {};
local http = { requests = {}, get = function () end, busy = function () return true; end };
local ctx = {
    progress = progress, save_progress = function () end, owns = function () return nil; end,
    http = http, json = { decode = function () return {}; end },
    expansions = settings.expansions, save_settings = function () end,
    ui_settings = settings, addon_path = 'C:\\Ashita\\addons\\questhelper\\',
};
local window = { width = 1120, height = 660 };

local function frame(label)
    local before = #printed;
    ui.render(state, window, ctx);
    check(#printed == before, label .. ': no window error');
    check(stacks.font == 0 and stacks.color == 0 and stacks.var == 0 and stacks.child == 0 and stacks.window == 0,
        label .. (': stacks balanced (font %d color %d var %d child %d window %d)'):format(stacks.font, stacks.color, stacks.var, stacks.child, stacks.window));
end

ui.show();
frame('font load frame');
ui.selected = nil;
frame('active tab, nothing selected');
ui.selected = e;
frame('active tab, quest with walkthrough');
ui.open_sections['sec_Notes'] = true;
ui.open_sections['npcs'] = true;
pressed['##qh_step3'] = true; -- click the second step (line 3)
frame('active tab, sections open, step clicked');
pressed['##qh_step3'] = nil;
hover_next = true;
frame('hovering everything (step location cards)');
hover_next = false;
check(tips > 0 and stacks.tip == 0, 'step hover opens a balanced location card');
check(next(progress) ~= nil, 'clicking a step saves it as the current step');
pressed['##qh_chain_Next'] = true;
frame('chain: next clicked');
pressed['##qh_chain_Next'] = nil;
check(ui.selected ~= e and ui.selected.kind == 'm', 'next opens the chained mission: ' .. tostring(ui.selected.name));
ui.selected = e;
pressed['##qh_chain_Previous'] = true;
frame('chain: previous clicked');
pressed['##qh_chain_Previous'] = nil;
check(ui.selected.external and ui.selected.wiki == 'Nowhere Quest', 'previous not in data opens its wiki page');
frame('external entry shown');
ui.selected = e;
ui.group = 'missions';
frame('active tab, missions group');
ui.open_search('bronze');
frame('search tab');
ui.search.status = 'current';
ui.search.kind = 'm';
frame('search tab, filtered');
-- Expansion choice in the sidebar.
ui.search.buffer[1], ui.search.status, ui.search.kind, ui.search.log = '', 'any', 'all', { kind = 'm', id = 3 };
frame('search tab, Zilart missions');
pressed['##qh_x_toau'] = true;
frame('search tab: Aht Urhgan clicked');
pressed['##qh_x_toau'] = nil;
frame('search tab, Aht Urhgan only');
check(ui.exp == 'toau' and ui.search.log == nil, 'picking an expansion drops a log it has nothing in');
local only = #ui.search.results > 50;
for _, r in ipairs(ui.search.results) do if (r.exp ~= 'toau') then only = false; end end
check(only, 'search lists only the picked expansion');
ui.tab, ui.group = 'active', 'all';
frame('active tab, expansion with nothing active');
settings.expansions.toau = false;
frame('active tab, picked expansion turned off');
check(ui.exp == nil, 'turning an expansion off clears the choice');
settings.expansions.toau = nil;
pressed['##qh_x_base'] = true;
frame('active tab: Original clicked');
pressed['##qh_x_base'] = nil;
frame('active tab, Original only');
check(ui.exp == 'base', 'expansion picked in the active tab');
ui.exp, ui.tab = nil, 'search';
ui.selected = database.search('', { kind = 'm', limit = 1 })[1];
frame('mission selected (wiki loading)');
-- Records of Eminence tab.
local roe = require('lib.roe');
roe.load();
local rs = roe.new_state();
ctx.roe_state = rs;
ui.tab = 'roe';
frame('records tab, no data');
local active = string.rep('\0', 4) .. string.char(12, 0xF0, 0x08, 0) .. string.rep('\0', 63 * 4);
roe.apply_active(rs, active);
check(rs.progress[12] == 143, 'records fixture decoded');
frame('records tab, in progress');
pressed['##qh_row1'] = true;
frame('records: select');
pressed['##qh_row1'] = nil;
check(ui.roe.selected ~= nil and ui.roe.selected.id == 12, 'clicking a record selects it');
frame('records: detail card');
pressed['##qh_roe_drop'] = true;
frame('records: drop (arm)');
check(#sent_packets == 0 and ui.roe.confirm_drop == 12, 'first drop click only asks to confirm');
frame('records: drop (confirm)');
pressed['##qh_roe_drop'] = nil;
check(#sent_packets == 1 and sent_packets[1].id == 0x10D, 'second click sends the drop packet');
roe.apply_active(rs, string.rep('\0', 4 + 64 * 4));
frame('records: server confirmed the drop');
check(ui.roe.message ~= nil and ui.roe.message[1] == 'Record dropped.', 'drop confirmed from the server update');
pressed['##qh_roe_take'] = true;
frame('records: take');
pressed['##qh_roe_take'] = nil;
check(#sent_packets == 2 and sent_packets[2].id == 0x10C and sent_packets[2].data[5] == 12, 'take sends 0x10C for the record');
roe.apply_active(rs, active);
frame('records: taken again');
check(currency_requests == 1, 'currencies asked for once (throttled)');
ui.roe.status = 'any';
ui.roe.buffer[1] = 'vanquish';
frame('records: all + search');
ui.roe.status = 'complete';
ui.roe.cat = roe.cats[1];
frame('records: completed in a category');
ui.tab = 'expansions';
frame('expansions tab');
pressed['##qh_exp_75'] = true;
frame('level 75 preset');
pressed['##qh_exp_75'] = nil;
check(settings.expansions.abyssea == false and settings.expansions.toau == true, 'level 75 preset applied');
local installs = 0;
ctx.update = { current = '1.1.0', updater = { state = 'available', latest = { version = '1.2.0' }, progress = { done = 0, total = 0 } },
    check = function () end, install = function () installs = installs + 1; end };
pressed['##qh_update'] = true;
frame('header update button');
pressed['##qh_update'] = nil;
check(installs == 1, 'header Update button starts the install');
ctx.update.updater.state = 'downloading';
ctx.update.updater.progress = { done = 3, total = 24 };
frame('header while downloading');
ui.settings_open = true;
frame('settings with updates section');
ctx.update.updater.state = 'error';
ctx.update.updater.error = 'could not reach GitHub';
pressed['##qh_upd_auto'] = true;
frame('settings: update error, auto-check toggled');
pressed['##qh_upd_auto'] = nil;
check(settings.auto_update_check == false, 'auto-check switch saves the setting');
for _, th in ipairs(require('lib.style').THEMES) do
    settings.theme = th.id;
    frame('settings, theme ' .. th.id);
end
check(calls.text > 100, 'text was drawn (' .. calls.text .. ' calls)');

-- Minimize to the pill, drag it, click to restore.
ui.settings_open = false;
ui.tab = 'active';
pressed['##qh_min'] = true;
frame('minimize button');
pressed['##qh_min'] = nil;
check(ui.is_minimized() and settings.minimized == true, 'minimize button sets minimized');
local texts_before = calls.text;
frame('pill');
check(calls.text > texts_before, 'pill drew its label');
active_now = true; mouse = { 100, 100 };
frame('pill drag start');
mouse = { 160, 130 };
frame('pill dragging');
check(settings.pill.x == 84 and settings.pill.y == 250, ('pill follows the drag (%d, %d)'):format(settings.pill.x, settings.pill.y));
active_now = false;
pressed['##qh_pill_btn'] = true;
frame('pill drag release');
check(ui.is_minimized(), 'releasing a drag does not restore');
frame('pill idle');
frame('pill click');
pressed['##qh_pill_btn'] = nil;
check(not ui.is_minimized(), 'clicking the pill restores the window');
ui.set_minimized(true);
ui.toggle();
check(ui.is_open[1] and not ui.is_minimized(), '/qh restores from the pill');

-- RoV tab: character on 2-8 (mission id 60).
state.missions[13].current = 60;
state.missions[13].progress = true;
ui.settings_open = false;
ui.selected = nil;
ui.tab = 'rov';
frame('rov tab');
check(ui.selected == database.mission(13, 60), 'rov tab selects the current mission');
check(questlog.mission_status(state, 13, 56) == 'complete', 'earlier RoV missions count as done');
ui.rov.show = 'all'; ui.rov.chapter = 3;
frame('rov tab, chapter 3, whole story');
ui.rov.show = 'done'; ui.rov.chapter = 0;
frame('rov tab, done');
pressed['##qh_rov_cur'] = true;
ui.selected = database.mission(13, 0);
frame('rov show current');
pressed['##qh_rov_cur'] = nil;
check(ui.selected == database.mission(13, 60) and ui.rov.show == 'todo', 'Show current jumps back to the current mission');
state.missions[13].current = nil; state.missions[13].progress = false;
frame('rov tab, no data');

-- An error inside a child must not leave the child open.
local orig = database.search;
database.search = function () error('boom'); end
ui.settings_open = false;
ui.tab = 'search';
ui.search.last = nil;
ui.render(state, window, ctx);
check(printed[#printed]:find('boom') ~= nil, 'error is reported');
check(stacks.child == 0 and stacks.window == 0 and stacks.font == 0, 'stacks balanced after an error');
database.search = orig;

print(failures == 0 and 'ALL PASSED' or (failures .. ' FAILED'));
os.exit(failures == 0 and 0 or 1);
