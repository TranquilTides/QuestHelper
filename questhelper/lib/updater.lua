--[[
* QuestHelper - updates from GitHub.
*
* Asks the GitHub API for the newest commit on main, then reads questhelper/manifest.txt
* at that exact commit from raw.githubusercontent.com (a file under the branch name can be
* cached for 5 minutes, a file under a commit id never changes), compares its version with the running one, and on request
* downloads every file it lists into a staging folder, checks each file's size, then copies
* them over the addon folder (questhelper.lua last) and reloads the addon.
* Downloads go through lib/http (Windows curl.exe under VanaCore).
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local updater = {
    host    = 'raw.githubusercontent.com',
    repo    = '/TranquilTides/QuestHelper/',
    branch  = 'main',
    api_host = 'api.github.com',
    ref     = nil,      -- commit id of main found by the last check (nil = use the branch name)
    page    = 'https://github.com/TranquilTides/QuestHelper',
    state   = 'idle',   -- idle | checking | current | available | downloading | installing | done | error
    latest  = nil,      -- parsed manifest { version, files = { { path, size } } }
    error   = nil,
    progress = { done = 0, total = 0 },
    checked_at = nil,
};

-- "1.10.2" > "1.9" etc. Returns -1, 0 or 1.
function updater.compare(a, b)
    local pa, pb = {}, {};
    for n in tostring(a):gmatch('%d+') do pa[#pa + 1] = tonumber(n); end
    for n in tostring(b):gmatch('%d+') do pb[#pb + 1] = tonumber(n); end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0;
        if (x ~= y) then return x < y and -1 or 1; end
    end
    return 0;
end

function updater.parse_manifest(text)
    local m = { files = {} };
    for line in (text or ''):gmatch('[^\r\n]+') do
        local v = line:match('^version%s+(%S+)');
        if (v) then m.version = v; end
        local path, size = line:match('^file%s+(%S+)%s+(%d+)');
        if (path) then
            -- Only plain relative paths inside the addon folder.
            if (not path:find('%.%.') and not path:find('^[/\\]') and not path:find(':')) then
                m.files[#m.files + 1] = { path = path, size = tonumber(size) };
            end
        end
    end
    if (m.version == nil or #m.files == 0) then return nil; end
    return m;
end

--[[
* Checks GitHub for a newer version.
* cb(state) is called when done: 'current', 'available' or 'error'.
--]]
function updater.base()
    return updater.repo .. (updater.ref or updater.branch) .. '/questhelper/';
end

-- The commit id from the GitHub API's branch answer ({"name":"main","commit":{"sha":"..."}).
function updater.parse_branch(body)
    local sha = tostring(body or ''):match('"sha"%s*:%s*"(%x+)"');
    if (sha ~= nil and #sha == 40) then return sha; end
    return nil;
end

local function fetch_manifest(http, current, cb)
    http.get(updater.host, updater.base() .. 'manifest.txt?t=' .. os.time(), function (res, err)
        updater.checked_at = os.time();
        local m = res and res.status == 200 and updater.parse_manifest(res.body) or nil;
        if (m == nil) then
            updater.state = 'error';
            updater.error = 'could not read the update list from GitHub' .. (err and (' (' .. tostring(err) .. ')') or '') .. '. Try again in a few minutes.';
        else
            updater.latest = m;
            updater.state = updater.compare(m.version, current) > 0 and 'available' or 'current';
        end
        if (cb) then cb(updater.state); end
    end);
end

function updater.check(http, current, cb)
    if (updater.state == 'checking' or updater.state == 'downloading' or updater.state == 'installing') then return; end
    updater.state, updater.error = 'checking', nil;
    http.get(updater.api_host, '/repos' .. updater.repo .. 'branches/' .. updater.branch, function (res)
        -- When the API can't be reached (or its hourly limit is used up) fall back to the branch name.
        updater.ref = res and res.status == 200 and updater.parse_branch(res.body) or nil;
        fetch_manifest(http, current, cb);
    end);
end

local function dirname(path)
    return path:match('^(.*)[/\\][^/\\]*$');
end

local function mkdirs(root, rel)
    local d = dirname(rel);
    if (d == nil) then return; end
    local acc = root;
    for part in d:gmatch('[^/\\]+') do
        acc = acc .. part .. '\\';
        pcall(function () ashita.fs.create_directory(acc); end);
    end
end

local function write_file(path, data)
    local f = io.open(path, 'wb');
    if (f == nil) then return false; end
    f:write(data);
    f:close();
    return true;
end

local function read_file(path)
    local f = io.open(path, 'rb');
    if (f == nil) then return nil; end
    local d = f:read('*a');
    f:close();
    return d;
end

--[[
* Downloads the latest version and installs it.
*
* @param {table} http - lib/http
* @param {string} addon_path - the addon folder, ending in a backslash
* @param {string} staging - a writable folder for the downloads, ending in a backslash
* @param {function} cb - cb(ok, message) when finished
--]]
function updater.install(http, addon_path, staging, cb)
    local m = updater.latest;
    if (m == nil or updater.state == 'downloading' or updater.state == 'installing') then return; end
    updater.state, updater.error = 'downloading', nil;
    updater.progress = { done = 0, total = #m.files };
    pcall(function () ashita.fs.create_directory(staging); end);

    local function fail(msg)
        updater.state, updater.error = 'error', msg;
        if (cb) then cb(false, msg); end
    end

    local function install_all()
        updater.state = 'installing';
        for _, f in ipairs(m.files) do
            local data = read_file(staging .. f.path:gsub('/', '\\'));
            if (data == nil or #data ~= f.size) then return fail('a downloaded file went missing: ' .. f.path); end
            mkdirs(addon_path, f.path);
            if (not write_file(addon_path .. f.path:gsub('/', '\\'), data)) then
                return fail('could not write ' .. f.path .. ' (is the folder read-only?)');
            end
        end
        updater.state = 'done';
        if (cb) then cb(true, m.version); end
    end

    local i = 0;
    local function next_file()
        i = i + 1;
        local f = m.files[i];
        if (f == nil) then return install_all(); end
        http.get(updater.host, updater.base() .. f.path .. '?t=' .. os.time(), function (res, err)
            if (res == nil or res.status ~= 200) then return fail(('download of %s failed: %s'):format(f.path, tostring(err))); end
            if (#res.body ~= f.size) then
                return fail(('%s is %d bytes, expected %d; try again in a few minutes'):format(f.path, #res.body, f.size));
            end
            mkdirs(staging, f.path);
            if (not write_file(staging .. f.path:gsub('/', '\\'), res.body)) then return fail('could not save ' .. f.path); end
            updater.progress.done = i;
            next_file();
        end);
    end
    next_file();
end

return updater;
