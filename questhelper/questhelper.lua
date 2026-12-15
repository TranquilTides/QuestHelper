--[[
* QuestHelper - an Ashita v4 addon for Final Fantasy XI.
*
* Shows your active quests and missions in a separate window and lets you search
* every quest and mission in the bundled database.
*
* Copyright (c) 2026 TranquilTides
*
* This program is free software: you can redistribute it and/or modify
* it under the terms of the GNU General Public License as published by
* the Free Software Foundation, either version 3 of the License, or
* (at your option) any later version.
*
* This program is distributed in the hope that it will be useful,
* but WITHOUT ANY WARRANTY; without even the implied warranty of
* MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
* GNU General Public License for more details.
*
* You should have received a copy of the GNU General Public License
* along with this program.  If not, see <https://www.gnu.org/licenses/>.
--]]

addon.name      = 'questhelper';
addon.author    = 'TranquilTides';
addon.version   = '1.2.2';
addon.desc      = 'Shows your active quests and missions and lets you search all of them.';
addon.link      = 'https://github.com/TranquilTides/QuestHelper';

require('common');
local chat     = require('chat');
local settings = require('settings');

local logs     = require('lib.logs');
local questlog = require('lib.questlog');
local database = require('lib.database');
local ui       = require('lib.ui');
local http     = require('lib.http');
local wiki     = require('lib.wiki');
local owned    = require('lib.owned');
local roe      = require('lib.roe');
local updater  = require('lib.updater');
local json     = require('json');

local PACKET_QUEST_MISSION_LOG = 0x056;
local PAYLOAD_FIRST = 0x04 + 1;   -- 1-based index of packet byte 0x04
local PAYLOAD_LAST  = 0x27 + 1;   -- 1-based index of packet byte 0x27 (end of the port field)

-- Window preferences (per character, via the settings library).
local default_settings = T{
    visible = false,
    window = T{ width = 1120, height = 660 },
    theme = 'aurora',
    auto_update_check = true,   -- look for a new version on tranquilxi.com at load and every 6 hours
    minimized = false,
    pill = T{ x = 24, y = 220 },
    -- Expansions this server has (see lib/logs.lua). Everything on by default.
    expansions = T{
        base = true, rotz = true, cop = true, toau = true, wotg = true, acp = true,
        amk = true, asa = true, abyssea = true, soa = true, rov = true, tvr = true,
    },
};

-- Raw 0x056 payloads, cached per character so the log survives an addon reload.
local default_cache = T{
    ports = T{},  -- ['0050'] = '<hex payload>'
    roe_active = '',          -- hex of the last 0x111 packet (Records of Eminence in progress)
    roe_log    = T{},         -- ['p0'..'p3'] = hex of the 0x112 completion pages
    roe_unity  = '',          -- hex of the last 0x110 (sparks, deeds)
    roe_currencies = '',      -- hex of the last 0x113 (sparks, unity accolades, deeds)
};

-- Steps the player picked by hand: ['q:<log>:<id>'] = step number.
local default_progress = T{
    steps = T{},
};

local qh = {
    settings   = settings.load(default_settings),
    cache      = settings.load(default_cache, 'questlog'),
    progress   = settings.load(default_progress, 'progress'),
    state      = questlog.new_state(),
    roe        = roe.new_state(),
    dirty      = false,
    last_write = 0,
};

--[[
* Rebuilds the decoded state from the cached payloads.
--]]
local function rebuild_roe()
    qh.roe = roe.new_state();
    if (qh.cache == nil) then return; end
    if (type(qh.cache.roe_active) == 'string' and qh.cache.roe_active ~= '') then
        roe.apply_active(qh.roe, questlog.from_hex(qh.cache.roe_active));
    end
    if (type(qh.cache.roe_currencies) == 'string' and qh.cache.roe_currencies ~= '') then
        roe.apply_currencies(qh.roe, questlog.from_hex(qh.cache.roe_currencies));
    end
    if (type(qh.cache.roe_unity) == 'string' and qh.cache.roe_unity ~= '') then
        roe.apply_unity(qh.roe, questlog.from_hex(qh.cache.roe_unity));
    end
    if (type(qh.cache.roe_log) == 'table') then
        for _, hex in pairs(qh.cache.roe_log) do
            if (type(hex) == 'string' and hex ~= '') then roe.apply_log(qh.roe, questlog.from_hex(hex)); end
        end
    end
end

local function rebuild_state()
    rebuild_roe();
    qh.state = questlog.new_state();
    if (qh.cache == nil or qh.cache.ports == nil) then
        return;
    end
    -- Apply the main mission port last so its nation value wins over older data.
    local keys = {};
    for k in pairs(qh.cache.ports) do keys[#keys + 1] = k; end
    table.sort(keys);
    for _, k in ipairs(keys) do
        local hex = qh.cache.ports[k];
        if (type(hex) == 'string') then
            questlog.apply(qh.state, questlog.from_hex(hex));
        end
    end
end

settings.register('settings', 'qh_settings_update', function (s)
    if (s ~= nil) then
        qh.settings = s;
    end
    ui.is_open[1] = qh.settings.visible == true;
end);

settings.register('progress', 'qh_progress_update', function (s)
    if (s ~= nil) then
        qh.progress = s;
    end
end);

settings.register('questlog', 'qh_questlog_update', function (s)
    if (s ~= nil) then
        qh.cache = s;
    end
    rebuild_state();
end);

local function msg(text)
    print(chat.header(addon.name):append(chat.message(text)));
end

local function print_help()
    local cmds = {
        { '/qh',                 'Toggle the QuestHelper window.' },
        { '/qh show | hide',     'Show or hide the window (show also restores it from the QH pill).' },
        { '/qh search <words>',  'Open the window on the Search tab with <words>.' },
        { '/qh status',          'Print how many quests and missions are tracked.' },
        { '/qh debug',           'Print the raw mission values from the last 0x056 packets.' },
        { '/qh clear',           'Forget the cached log for this character.' },
        { '/qh wikiclear',       'Forget wiki pages loaded this session (cached files stay).' },
        { '/qh update',          'Check tranquilxi.com for a new version and install it.' },
        { '/qh version',         'Print the installed version and the latest on tranquilxi.com.' },
    };
    print(chat.header(addon.name):append(chat.message('Commands (/questhelper also works):')));
    for _, c in ipairs(cmds) do
        print(chat.header(addon.name):append(chat.success(c[1])):append(chat.message(' - ' .. c[2])));
    end
end


--[[
* Updates from the tranquilxi.com update server (lib/updater.lua).
--]]
local update = {
    next_check = os.time() + 15,     -- first check shortly after load
    announced  = nil,
};

local function addon_dir()
    local p = addon.path or '';
    if (p ~= '' and not p:match('[\\/]$')) then p = p .. '\\'; end
    return p;
end

function update.check(manual, then_install)
    updater.check(http, addon.version, function (state)
        if (state == 'available') then
            if (then_install) then return update.install(); end
            if (manual or update.announced ~= updater.latest.version) then
                update.announced = updater.latest.version;
                msg(('Version %s is available (you have %s). Type /qh update or press Update in the window.'):format(updater.latest.version, addon.version));
            end
        elseif (manual and state == 'current') then
            msg(('You have the latest version (%s).'):format(addon.version));
        elseif (manual) then
            msg('Update check failed: ' .. tostring(updater.error));
        end
    end);
end

function update.install()
    if (updater.state ~= 'available') then return update.check(true, true); end
    if (addon_dir() == '') then return msg('Update failed: the addon folder is unknown.'); end
    msg(('Downloading version %s...'):format(updater.latest.version));
    local staging = ('%s\\config\\addons\\%s\\update\\'):format(AshitaCore:GetInstallPath(), addon.name);
    updater.install(http, addon_dir(), staging, function (ok, info)
        if (ok) then
            msg(('Installed version %s. Reloading...'):format(info));
            settings.save();
            settings.save('questlog');
            settings.save('progress');
            AshitaCore:GetChatManager():QueueCommand(1, '/addon reload ' .. addon.name);
        else
            msg('Update failed: ' .. tostring(info) .. '. Nothing was changed if the download failed; try /qh update again.');
        end
    end);
end

--[[
* event: load
--]]
ashita.events.register('load', 'qh_load', function ()
    local nq, nm = database.load();
    roe.load();
    wiki.init(AshitaCore:GetInstallPath(), addon.name);
    if (http.init(wiki.cache_dir) == nil) then
        msg('curl.exe was not found; wiki pages will use the built-in TLS client, which some launchers block.');
    end
    rebuild_state();
    ui.is_open[1] = qh.settings.visible == true;
    msg(('Loaded %d quests and %d missions. Type /qh to open the window.'):format(nq, nm));
end);

--[[
* event: unload
--]]
ashita.events.register('unload', 'qh_unload', function ()
    qh.settings.visible = ui.is_open[1];
    settings.save();
    settings.save('questlog');
    settings.save('progress');
end);

--[[
* event: packet_in
* Captures the quest/mission log packet (0x056).
--]]
ashita.events.register('packet_in', 'qh_packet_in', function (e)
    if (e.id == roe.PACKET_ACTIVE) then
        local data = e.data:sub(1, roe.ACTIVE_LAST);
        roe.apply_active(qh.roe, data);
        qh.cache.roe_active = questlog.to_hex(data);
        qh.dirty = true;
        qh.last_write = os.time();
        return;
    end
    if (e.id == roe.PACKET_UNITY or e.id == roe.PACKET_CURRENCIES) then
        local last = e.id == roe.PACKET_UNITY and roe.UNITY_LAST or roe.CURRENCIES_LAST;
        local data = e.data:sub(1, last);
        if (e.id == roe.PACKET_UNITY) then
            roe.apply_unity(qh.roe, data);
            qh.cache.roe_unity = questlog.to_hex(data);
        else
            roe.apply_currencies(qh.roe, data);
            qh.cache.roe_currencies = questlog.to_hex(data);
        end
        qh.dirty = true;
        qh.last_write = os.time();
        return;
    end
    if (e.id == roe.PACKET_LOG) then
        local data = e.data:sub(1, roe.LOG_LAST);
        local page = roe.apply_log(qh.roe, data);
        if (page ~= nil) then
            if (type(qh.cache.roe_log) ~= 'table') then qh.cache.roe_log = T{}; end
            qh.cache.roe_log['p' .. page] = questlog.to_hex(data);
            qh.dirty = true;
            qh.last_write = os.time();
        end
        return;
    end
    if (e.id ~= PACKET_QUEST_MISSION_LOG) then
        return;
    end

    local payload = e.data:sub(PAYLOAD_FIRST, PAYLOAD_LAST);
    local port = questlog.apply(qh.state, payload);
    if (port ~= nil) then
        qh.cache.ports[('%04X'):format(port)] = questlog.to_hex(payload);
        qh.dirty = true;
        qh.last_write = os.time();
    end
end);

--[[
* event: command
--]]
ashita.events.register('command', 'qh_command', function (e)
    local args = e.command:args();
    if (#args == 0 or not args[1]:any('/qh', '/questhelper')) then
        return;
    end
    e.blocked = true;

    if (#args == 1) then
        ui.toggle();
        return;
    end

    local sub = args[2]:lower();
    if (sub == 'show') then
        ui.show();
    elseif (sub == 'hide') then
        ui.hide();
    elseif (sub == 'search' or sub == 'find') then
        ui.open_search(table.concat(args, ' ', 3));
    elseif (sub == 'status') then
        local nq, nc = 0, 0;
        for _, l in ipairs(logs.quests) do
            for _ in pairs(qh.state.quests[l.id].current) do nq = nq + 1; end
            for _ in pairs(qh.state.quests[l.id].complete) do nc = nc + 1; end
        end
        local np = 0;
        for _ in pairs(qh.state.ports) do np = np + 1; end
        msg(('%d active quests, %d completed quests, %d log packets seen.'):format(nq, nc, np));
        local rc = 0;
        for _ in pairs(qh.roe.complete) do rc = rc + 1; end
        msg(roe.has_data(qh.roe) and ('Records of Eminence: %d in progress, %d completed, %s sparks.'):format(#qh.roe.active, roe.completed_count(qh.roe), tostring(qh.roe.sparks or '?'))
            or 'Records of Eminence: no data yet (sent at login; the server may have RoE turned off).');
    elseif (sub == 'debug') then
        local keys = {};
        for k in pairs(qh.state.raw) do keys[#keys + 1] = k; end
        table.sort(keys);
        if (#keys == 0) then
            msg('No mission packet seen yet. Zone once and try again.');
        end
        for _, k in ipairs(keys) do
            msg(('%s = %d (0x%X)'):format(k, qh.state.raw[k], qh.state.raw[k]));
        end
        if (qh.state.nation ~= nil) then
            msg(('nation = %d'):format(qh.state.nation));
        end
    elseif (sub == 'update') then
        update.install();
    elseif (sub == 'version') then
        msg(('Installed: %s. Latest on tranquilxi.com: %s.'):format(addon.version, updater.latest and updater.latest.version or 'checking...'));
        if (updater.latest == nil) then update.check(true); end
    elseif (sub == 'wikiclear') then
        wiki.pages = {};
        msg('Wiki pages will be reloaded from the cache or the wiki.');
    elseif (sub == 'clear') then
        qh.cache.ports = T{};
        qh.cache.roe_active = '';
        qh.cache.roe_log = T{};
        qh.cache.roe_unity = '';
        qh.cache.roe_currencies = '';
        rebuild_state();
        settings.save('questlog');
        msg('Cleared the cached quest log. Zone to receive it again.');
    else
        print_help();
    end
end);

--[[
* event: d3d_present
* Renders the window and writes the cache to disk shortly after the last log packet.
--]]
ashita.events.register('d3d_present', 'qh_present', function ()
    http.update();

    if (qh.settings.auto_update_check ~= false and os.time() >= update.next_check) then
        update.next_check = os.time() + 6 * 3600;
        update.check(false);
    end

    local was_open = ui.is_open[1];
    if (was_open) then
        owned.refresh(false);
    end
    ui.render(qh.state, qh.settings.window, {
        progress      = qh.progress.steps,
        save_progress = function () settings.save('progress'); end,
        owns          = owned.owns,
        http          = http,
        json          = json,
        expansions    = qh.settings.expansions,
        save_settings = function () settings.save(); end,
        ui_settings   = qh.settings,
        roe_state     = qh.roe,
        update        = { current = addon.version, updater = updater, check = function () update.check(true); end, install = update.install },
        addon_path    = addon.path,
    });

    if (was_open ~= ui.is_open[1] or qh.settings.visible ~= ui.is_open[1]) then
        qh.settings.visible = ui.is_open[1];
        settings.save();
    end

    -- The server sends ~25 log packets in a burst on zone-in; save once after it settles.
    if (qh.dirty and os.time() - qh.last_write > 2) then
        qh.dirty = false;
        settings.save('questlog');
    end
end);
