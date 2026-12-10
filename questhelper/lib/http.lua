--[[
* QuestHelper - non-blocking HTTPS GET.
*
* Uses the LuaSocket and LuaSec copies bundled with Ashita v4. Each request runs
* as a coroutine that is resumed once per frame (http.update() from d3d_present),
* so the game never waits on the network.
*
* Ashita refuses TLS on addon sockets (seen in game: "tls setup failed: TLS over an
* addon..."), so on Windows the default backend runs the curl.exe that ships with
* Windows 10/11 as a hidden process (via wscript, so no console window appears) and
* polls for its output file. LuaSec is only
* used when curl.exe is missing.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local http = {
    requests = {},   -- active requests
    timeout  = 20,   -- seconds per request
    temp_dir = nil,  -- folder for curl downloads (set by http.init)
    curl     = nil,  -- path to curl.exe when found
    counter  = 0,
};

local socket_ok, socket = pcall(require, 'socket');
local ssl_ok, ssl = pcall(require, 'socket.ssl');

http.available = socket_ok and ssl_ok;

local function yield()
    coroutine.yield();
end

local function decode_chunked(body)
    local out, pos = {}, 1;
    while true do
        local line_end = body:find('\r\n', pos, true);
        if (line_end == nil) then break; end
        local size = tonumber(body:sub(pos, line_end - 1):match('^%x+'), 16);
        if (size == nil or size == 0) then break; end
        out[#out + 1] = body:sub(line_end + 2, line_end + 1 + size);
        pos = line_end + 2 + size + 2;
    end
    return table.concat(out);
end
http.decode_chunked = decode_chunked;

--[[
* Splits a raw HTTP response into status, headers and body.
--]]
local function parse_response(raw)
    local head_end = raw:find('\r\n\r\n', 1, true);
    if (head_end == nil) then
        return nil, 'malformed response';
    end
    local head = raw:sub(1, head_end - 1);
    local body = raw:sub(head_end + 4);
    local status = tonumber(head:match('^HTTP/%d%.%d (%d+)'));
    local headers = {};
    for k, v in head:gmatch('\r\n([^:\r\n]+):%s*([^\r\n]*)') do
        headers[k:lower()] = v;
    end
    if ((headers['transfer-encoding'] or ''):lower():find('chunked', 1, true)) then
        body = decode_chunked(body);
    end
    return { status = status, headers = headers, body = body };
end
http.parse_response = parse_response;

local function request_co(host, path, deadline)
    local tcp = socket.tcp();
    tcp:settimeout(0);

    -- Connect (DNS lookup is the only blocking part).
    local ok, err = tcp:connect(host, 443);
    if (not ok and err ~= 'timeout' and err ~= 'Operation already in progress') then
        tcp:close();
        return nil, 'connect failed: ' .. tostring(err);
    end
    while true do
        local _, writable = socket.select(nil, { tcp }, 0);
        if (writable ~= nil and #writable > 0) then break; end
        if (os.time() > deadline) then tcp:close(); return nil, 'connect timed out'; end
        yield();
    end

    -- TLS handshake.
    local conn, werr = ssl.wrap(tcp, {
        mode     = 'client',
        protocol = 'any',
        options  = { 'all', 'no_sslv2', 'no_sslv3', 'no_tlsv1' },
        verify   = 'none',
    });
    if (conn == nil) then
        tcp:close();
        return nil, 'tls setup failed: ' .. tostring(werr);
    end
    conn:sni(host);
    conn:settimeout(0);
    while true do
        local hs_ok, hs_err = conn:dohandshake();
        if (hs_ok) then break; end
        if (hs_err ~= 'wantread' and hs_err ~= 'wantwrite' and hs_err ~= 'timeout') then
            conn:close();
            return nil, 'tls handshake failed: ' .. tostring(hs_err);
        end
        if (os.time() > deadline) then conn:close(); return nil, 'tls handshake timed out'; end
        yield();
    end

    -- Send the request. Connection: close lets us read until the server hangs up.
    local req = table.concat({
        ('GET %s HTTP/1.1'):format(path),
        ('Host: %s'):format(host),
        'User-Agent: QuestHelper-Ashita-Addon/0.2 (+https://github.com/TranquilTides/QuestHelper)',
        'Accept: application/json',
        'Connection: close',
        '', '',
    }, '\r\n');
    local sent = 0;
    while sent < #req do
        local last, serr, partial = conn:send(req, sent + 1);
        if (last ~= nil) then
            sent = last;
        elseif (serr == 'wantwrite' or serr == 'wantread' or serr == 'timeout') then
            sent = partial or sent;
            if (os.time() > deadline) then conn:close(); return nil, 'send timed out'; end
            yield();
        else
            conn:close();
            return nil, 'send failed: ' .. tostring(serr);
        end
    end

    -- Read until the server closes the connection.
    local chunks = {};
    while true do
        local data, rerr, partial = conn:receive(8192);
        if (data ~= nil) then
            chunks[#chunks + 1] = data;
        else
            if (partial ~= nil and #partial > 0) then
                chunks[#chunks + 1] = partial;
            end
            if (rerr == 'closed') then
                break;
            elseif (rerr == 'wantread' or rerr == 'wantwrite' or rerr == 'timeout') then
                if (os.time() > deadline) then conn:close(); return nil, 'read timed out'; end
                yield();
            else
                conn:close();
                return nil, 'read failed: ' .. tostring(rerr);
            end
        end
    end
    conn:close();

    return parse_response(table.concat(chunks));
end

--[[
* Sets the download folder and looks for curl.exe.
--]]
function http.init(temp_dir)
    http.temp_dir = temp_dir;
    local candidates = {
        (os.getenv('SystemRoot') or 'C:\\Windows') .. '\\System32\\curl.exe',
        (os.getenv('SystemRoot') or 'C:\\Windows') .. '\\Sysnative\\curl.exe',
    };
    for _, c in ipairs(candidates) do
        local ok, exists = pcall(function () return ashita.fs.exists(c); end);
        if (ok and exists) then
            http.curl = c;
            break;
        end
    end
    local ws = (os.getenv('SystemRoot') or 'C:\\Windows') .. '\\System32\\wscript.exe';
    local ok, exists = pcall(function () return ashita.fs.exists(ws); end);
    if (not (ok and exists)) then
        http.curl = nil; -- no hidden launcher; fall back to LuaSec
    end
    http.wscript = ws;
    return http.curl;
end

local function read_file(path)
    local f = io.open(path, 'rb');
    if (f == nil) then return nil; end
    local data = f:read('*a');
    f:close();
    return data;
end

--[[
* curl backend: curl writes <name>.part; while curl has the file open Windows refuses
* to rename it, so a successful rename to <name>.done means the download finished.
* --fail makes curl write nothing on HTTP errors, which then ends in a timeout.
--]]
local function curl_co(host, path, deadline)
    http.counter = http.counter + 1;
    local base = ('%sdl_%d_%d'):format(http.temp_dir, os.time(), http.counter);
    local part, done = base .. '.part', base .. '.done';
    local cmd = ('"%s" -s -L --fail --compressed -m %d -A "QuestHelper-Ashita-Addon/0.2" -o "%s" "https://%s%s"'):format(
        http.curl, http.timeout, part, host, path);

    -- Starting curl.exe directly flashes a console window (Ashita ignores the hide flag),
    -- so run it through a one-line VBScript: wscript has no console, and Run(..., 0)
    -- starts curl hidden.
    local vbs = base .. '.vbs';
    local f = io.open(vbs, 'w');
    if (f == nil) then
        return nil, 'could not write ' .. vbs;
    end
    f:write(('CreateObject("WScript.Shell").Run "%s", 0, False\r\n'):format((cmd:gsub('"', '""'))));
    f:close();
    ashita.misc.execute(http.wscript, ('//B //Nologo "%s"'):format(vbs), 0);

    local frames = 0;
    while true do
        frames = frames + 1;
        if (frames % 10 == 0) then -- check the file roughly 6 times a second
            if (ashita.fs.exists(part) and ashita.fs.rename(part, done)) then
                local body = read_file(done);
                pcall(function () ashita.fs.remove(done); end);
                pcall(function () ashita.fs.remove(vbs); end);
                if (body == nil or body == '') then
                    return nil, 'empty response';
                end
                return { status = 200, headers = {}, body = body };
            end
        end
        if (os.time() > deadline) then
            pcall(function () ashita.fs.remove(part); end);
            pcall(function () ashita.fs.remove(vbs); end);
            return nil, 'download failed or timed out (curl)';
        end
        yield();
    end
end

--[[
* Starts a GET request.
*
* @param {string} host - Host name, e.g. 'www.bg-wiki.com'.
* @param {string} path - Path and query, e.g. '/api.php?...'.
* @param {function} callback - Called as callback(response, err). response = { status, headers, body }.
--]]
function http.get(host, path, callback)
    local deadline = os.time() + http.timeout + 5;
    local co;
    if (http.curl ~= nil and http.temp_dir ~= nil) then
        co = coroutine.create(function () return curl_co(host, path, deadline); end);
    elseif (http.available) then
        co = coroutine.create(function () return request_co(host, path, deadline); end);
    else
        callback(nil, 'no way to download: curl.exe not found and LuaSec is unavailable');
        return;
    end
    http.requests[#http.requests + 1] = { co = co, callback = callback };
end

--[[
* Advances all active requests. Call once per frame.
--]]
function http.update()
    for i = #http.requests, 1, -1 do
        local r = http.requests[i];
        local ok, res, err = coroutine.resume(r.co);
        if (not ok) then
            table.remove(http.requests, i);
            r.callback(nil, 'request error: ' .. tostring(res));
        elseif (coroutine.status(r.co) == 'dead') then
            table.remove(http.requests, i);
            r.callback(res, err);
        end
    end
end

function http.busy()
    return #http.requests > 0;
end

return http;
