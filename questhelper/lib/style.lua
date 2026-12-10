--[[
* QuestHelper - drawing kit.
*
* The look follows the CatsEyeXI VanaCore addons (Auction House, Party Finder): a dark glass
* window with an aurora header, Rajdhani display type over Inter body text, pills, chips and
* icon buttons, and switchable colour themes. Written for QuestHelper; works in VanaCore and in
* plain Ashita v4 (both use ImGui 1.92). Without the bundled fonts it falls back to ImGui's
* default font, and icons are only drawn when the default font carries Font Awesome.
*
* Fonts: Inter and Rajdhani, SIL Open Font License 1.1 (see fonts/LICENSE-*.txt).
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local imgui = require('imgui');

local K = {};

-------------------------------------------------------------------------------
-- Themes. Palettes only; shared colours are the same in every theme.
-------------------------------------------------------------------------------
K.THEMES = {
    { id = 'aurora', name = 'Aurora', palette = {
        bg = '#0B0D14', glass = '#12151F', card = '#171B29', card_hi = '#1F2538', line = '#262C3F', well = '#090B11',
        accent = '#7C8CFF', accent2 = '#B07CFF', cyan = '#5BE0FF' } },
    { id = 'gems', name = 'Gems', palette = {
        bg = '#07100B', glass = '#0C1912', card = '#102118', card_hi = '#162C20', line = '#1F3A2B', well = '#050B08',
        accent = '#35E08C', accent2 = '#B07CFF', cyan = '#7CFFC4' } },
    { id = 'ember', name = 'Ember', palette = {
        bg = '#140B08', glass = '#1C110C', card = '#231510', card_hi = '#2E1C15', line = '#3A241B', well = '#0E0705',
        accent = '#FF7A45', accent2 = '#FFB36B', cyan = '#FFD166' } },
    { id = 'ninja', name = 'Ninja', palette = {
        bg = '#0A0C12', glass = '#10131C', card = '#151A26', card_hi = '#1C2333', line = '#28304A', well = '#06080D',
        accent = '#5B8CFF', accent2 = '#5EC4D9', cyan = '#8FE3FF' } },
    { id = 'jade', name = 'Jade', palette = {
        bg = '#081412', glass = '#0E1C1A', card = '#122422', card_hi = '#192F2C', line = '#254240', well = '#050D0C',
        accent = '#4FD1C5', accent2 = '#FF8FB8', cyan = '#A8F0E6' } },
    { id = 'rose', name = 'Rose', palette = {
        bg = '#150A10', glass = '#1D0F17', card = '#26141E', card_hi = '#321B28', line = '#43263A', well = '#0D060A',
        accent = '#FF6FA5', accent2 = '#FFA3C7', cyan = '#FFC2DB' } },
    { id = 'harvest', name = 'Harvest', palette = {
        bg = '#0F0A16', glass = '#160F21', card = '#1C142B', card_hi = '#261B3A', line = '#352A4C', well = '#09060E',
        accent = '#9D7BFF', accent2 = '#FFB347', cyan = '#FFD166' } },
};
K.THEME_BY_ID = {};
for _, t in ipairs(K.THEMES) do K.THEME_BY_ID[t.id] = t; end

local SHARED = {
    text = '#F1F3F9', dim = '#8F97AD', faint = '#5A627C', ok = '#5EE39A', warn = '#FFCC5B',
    danger = '#FF6B6B', gold = '#FFD166', ink = '#0B0D14',
};

local P = {};
K.P = P;

function K.apply_theme(id)
    local theme = K.THEME_BY_ID[id] or K.THEMES[1];
    for k, v in pairs(SHARED) do P[k] = v; end
    for k, v in pairs(theme.palette) do P[k] = v; end
    return theme;
end
K.apply_theme('aurora');

-------------------------------------------------------------------------------
-- Colour helpers.
-------------------------------------------------------------------------------
local function rgba(hex, a)
    return {
        tonumber(hex:sub(2, 3), 16) / 255,
        tonumber(hex:sub(4, 5), 16) / 255,
        tonumber(hex:sub(6, 7), 16) / 255,
        (#hex >= 9 and tonumber(hex:sub(8, 9), 16) / 255 or 1) * (a or 1),
    };
end

local function u32(hex, a)
    local c = rgba(hex, a);
    local function b(v) return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5); end
    return b(c[4]) * 16777216 + b(c[3]) * 65536 + b(c[2]) * 256 + b(c[1]);
end

local function mix(a, b, t)
    local ca, cb = rgba(a), rgba(b);
    local function h(v) return ('%02X'):format(math.floor(math.max(0, math.min(1, v)) * 255 + 0.5)); end
    return '#' .. h(ca[1] + (cb[1] - ca[1]) * t) .. h(ca[2] + (cb[2] - ca[2]) * t) .. h(ca[3] + (cb[3] - ca[3]) * t);
end

K.rgba, K.u32, K.mix = rgba, u32, mix;

-------------------------------------------------------------------------------
-- Fonts and icons.
-------------------------------------------------------------------------------
K.T = { title = 28, h1 = 21, h2 = 17, body = 15, small = 13, tiny = 11 };
local T = K.T;
local F = { loaded = false };
K.F = F;

function K.load_fonts(addon_path)
    if (F.loaded) then return; end
    F.loaded = true;
    F.default = imgui.GetFont();
    local dir = addon_path or '';
    if (dir ~= '' and not dir:match('[\\/]$')) then dir = dir .. '\\'; end
    dir = dir .. 'fonts\\';
    local function try(file, size)
        local f = io.open(dir .. file, 'rb');
        if (f == nil) then return nil; end
        f:close();
        local ok, font = pcall(imgui.AddFontFromFileTTF, dir .. file, size);
        if (ok and font ~= nil) then return font; end
        return nil;
    end
    F.text  = try('Inter-Regular.ttf', 18) or F.default;
    F.semi  = try('Inter-SemiBold.ttf', 18) or F.text;
    F.bold  = try('Inter-Bold.ttf', 18) or F.semi;
    F.disp  = try('Rajdhani-SemiBold.ttf', 24) or F.semi;
    F.dispb = try('Rajdhani-Bold.ttf', 24) or F.disp;
    F.custom = F.text ~= F.default;

    -- Icons come from the default font when it carries Font Awesome (VanaCore's does).
    F.icons = F.default;
    local ok, has = pcall(function () return F.default:IsGlyphInFont(0xF013); end);
    F.has_icons = ok and has == true;
end

-- Font Awesome code points used by the window.
local FA = {
    gear = 0xF013, xmark = 0xF00D, ['window-minimize'] = 0xF2D1, ['rotate-right'] = 0xF2F9, ['magnifying-glass'] = 0xF002,
    ['list-check'] = 0xF0AE, ['layer-group'] = 0xF5FD, ['book-open'] = 0xF518, flag = 0xF024,
    scroll = 0xF70E, check = 0xF00C, ['circle-check'] = 0xF058, ['location-dot'] = 0xF3C5,
    ['arrow-up-right-from-square'] = 0xF08E, copy = 0xF0C5, ['chevron-right'] = 0xF054, ['chevron-down'] = 0xF078, ['chevron-left'] = 0xF053,
    ['circle-info'] = 0xF05A, ['triangle-exclamation'] = 0xF071, ['hourglass-half'] = 0xF252,
    crown = 0xF521, compass = 0xF14E, star = 0xF005, ['wand-magic-sparkles'] = 0xE2CA,
    ['circle-dot'] = 0xF192, ['square-check'] = 0xF14A, square = 0xF0C8, palette = 0xF53F,
    user = 0xF007, ['map'] = 0xF279, music = 0xF001,
};
local fa_cache = {};
local function fa(name)
    local s = fa_cache[name];
    if (s == nil) then
        local c = FA[name] or 0xF128;
        s = string.char(224 + math.floor(c / 4096), 128 + math.floor(c / 64) % 64, 128 + c % 64);
        fa_cache[name] = s;
    end
    return s;
end

-------------------------------------------------------------------------------
-- Text.
-------------------------------------------------------------------------------
local function push_font(font, size)
    imgui.PushFont(font or F.text or imgui.GetFont(), size or T.body);
end
K.push_font = push_font;

function K.measure(str, font, size)
    push_font(font, size);
    local ok, w, h = pcall(imgui.CalcTextSize, str);
    imgui.PopFont();
    if (not ok) then return 0, size or T.body; end
    return w, h;
end
local measure = K.measure;

function K.text(dl, x, y, str, color, font, size, alpha)
    dl:AddText(font or F.text or imgui.GetFont(), size or T.body, { x, y }, u32(color, alpha), str);
end
local text = K.text;

function K.text_mid(dl, x, cy, str, color, font, size, alpha)
    local _, h = measure(str, font, size);
    text(dl, x, cy - h / 2, str, color, font, size, alpha);
end

function K.text_center(dl, x, cy, w, str, color, font, size, alpha)
    local tw, th = measure(str, font, size);
    text(dl, x + (w - tw) / 2, cy - th / 2, str, color, font, size, alpha);
end

-- Shortens text to fit max_w with "...".
function K.fit(str, font, size, max_w)
    if (measure(str, font, size) <= max_w) then return str; end
    local n = #str;
    while (n > 1 and measure(str:sub(1, n) .. '...', font, size) > max_w) do n = n - 1; end
    return str:sub(1, n) .. '...';
end

function K.gradient_text(dl, x, y, str, left, right, font, size)
    local n = #str;
    for i = 1, n do
        local before = i > 1 and measure(str:sub(1, i - 1), font, size) or 0;
        text(dl, x + before, y, str:sub(i, i), mix(left, right, (i - 0.5) / n), font, size);
    end
end

-- Draws an icon centred at cx, cy. Returns false when icons are not available.
function K.icon(dl, cx, cy, name, color, size, alpha)
    if (not F.has_icons) then return false; end
    local s = fa(name);
    local w, h = measure(s, F.icons, size);
    text(dl, cx - w / 2, cy - h / 2, s, color, F.icons, size, alpha);
    return true;
end
local icon = K.icon;

-------------------------------------------------------------------------------
-- Shapes.
-------------------------------------------------------------------------------
function K.shadow(dl, x, y, w, h, radius, strength)
    strength = strength or 1;
    for i = 4, 1, -1 do
        dl:AddRectFilled({ x - i, y + i * 1.5 }, { x + w + i, y + h + i * 1.5 }, u32('#000000', 0.09 * strength), radius + i);
    end
end

function K.panel(dl, x, y, w, h, bg, radius, border, alpha)
    radius = radius or 12;
    alpha = alpha or 1;
    dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(bg or P.glass, alpha), radius);
    dl:AddRect({ x, y }, { x + w, y + h }, u32(border or P.line, 0.9 * alpha), radius, 0, 1);
    dl:AddRect({ x + 1, y + 1 }, { x + w - 1, y + h - 1 }, u32('#FFFFFF', 0.035 * alpha), radius, 0, 1);
end

-- A rounded label. Returns its width and height.
function K.pill(dl, x, y, label, bg, fg, font, size, icon_name)
    font = font or F.semi;
    size = size or T.tiny;
    local pad = 8;
    local tw, th = measure(label, font, size);
    local iw = (icon_name and F.has_icons) and (th + 4) or 0;
    local w, h = tw + iw + pad * 2, th + 7;
    if (dl ~= nil) then
        dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(bg), h / 2);
        if (iw > 0) then icon(dl, x + pad + th / 2, y + h / 2, icon_name, fg, size); end
        text(dl, x + pad + iw, y + 3.5, label, fg, font, size);
    end
    return w, h;
end

-- The header's coloured glow: accent at the top left, accent2 at the right, fading to glass.
function K.aurora(dl, x, y, w, h, t, radius)
    local a = 0.5 + 0.5 * math.sin(t * 0.6);
    local b = 0.5 + 0.5 * math.sin(t * 0.9 + 2);
    local c1, c2 = mix(P.accent, P.cyan, a), mix(P.accent2, P.accent, b);
    dl:PushClipRect({ x, y }, { x + w, y + h }, true);
    local r = radius or 16;
    dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(P.glass), r, ImDrawFlags_RoundCornersTop or 48);
    dl:AddRectFilledMultiColor({ x, y + r }, { x + w, y + h },
        u32(c1, 0.26), u32(c2, 0.16), u32(P.glass, 0), u32(P.glass, 0));
    dl:AddRectFilledMultiColor({ x + r, y }, { x + w - r, y + r },
        u32(c1, 0.30), u32(c2, 0.18), u32(c2, 0.16), u32(c1, 0.26));
    for i = 1, 3 do
        local ox = x + w * (0.25 + 0.28 * (i - 1)) + math.sin(t * 0.35 + i * 2) * w * 0.12;
        local oy = y + h * 0.4 + math.cos(t * 0.5 + i) * h * 0.25;
        local col = i == 1 and P.cyan or (i == 2 and P.accent2 or P.accent);
        for k = 5, 1, -1 do
            dl:AddCircleFilled({ ox, oy }, 22 * k, u32(col, 0.022), 24);
        end
    end
    local gx = x + 24;
    while (gx < x + w) do
        dl:AddRectFilledMultiColor({ gx, y }, { gx + 1, y + h }, u32('#FFFFFF', 0.025), u32('#FFFFFF', 0.025), u32('#FFFFFF', 0), u32('#FFFFFF', 0));
        gx = gx + 28;
    end
    dl:PopClipRect();
end

-- A section heading: small display caps in accent2 and a rule to the right. Returns the next y.
function K.section(dl, x, y, w, label, icon_name)
    local lx = x;
    if (icon_name and icon(dl, x + 6, y + 7, icon_name, P.accent2, T.tiny)) then
        lx = x + 16;
    end
    K.text_mid(dl, lx, y + 7, label, P.accent2, F.disp, T.small);
    local lw = measure(label, F.disp, T.small);
    dl:AddLine({ lx + lw + 10, y + 7 }, { x + w, y + 7 }, u32(P.line), 1);
    return y + 22;
end

-------------------------------------------------------------------------------
-- Interaction.
-------------------------------------------------------------------------------
local hover = {};
K.dt = 0.016;

-- An invisible hit area at the cursor. Returns pressed, hovered, eased hover (0..1).
function K.hit(key, w, h)
    local pressed = imgui.InvisibleButton(key, { math.max(1, w), math.max(1, h) });
    local hovered = imgui.IsItemHovered();
    local v = hover[key] or 0;
    v = v + ((hovered and 1 or 0) - v) * math.min(1, K.dt * 14);
    hover[key] = v;
    if (hovered) then imgui.SetMouseCursor(ImGuiMouseCursor_Hand or 7); end
    return pressed, hovered, v;
end
local hit = K.hit;

-- kind: 'solid' (accent fill), 'ghost' (tinted outline) or nil (card).
function K.button(dl, key, x, y, w, h, label, color, kind, icon_name, font, size)
    imgui.SetCursorScreenPos({ x, y });
    local pressed, hovered, hv = hit(key, w, h);
    font = font or F.semi;
    size = size or T.small;
    local r = 9;
    color = color or P.accent;
    if (kind == 'solid') then
        dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(color), r);
        dl:AddRectFilledMultiColor({ x + r / 2, y }, { x + w - r / 2, y + h }, u32('#FFFFFF', 0.14), u32('#FFFFFF', 0.08), u32(P.ink, 0.12), u32(P.ink, 0.06));
        dl:AddRect({ x, y }, { x + w, y + h }, u32('#FFFFFF', 0.18 + 0.2 * hv), r, 0, 1);
    elseif (kind == 'ghost') then
        dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(color, 0.07 + 0.12 * hv), r);
        dl:AddRect({ x, y }, { x + w, y + h }, u32(color, 0.35 + 0.5 * hv), r, 0, 1);
    else
        dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(mix(P.card, P.card_hi, hv)), r);
        dl:AddRect({ x, y }, { x + w, y + h }, u32(P.line), r, 0, 1);
    end
    local fg = kind == 'solid' and P.ink or (kind == 'ghost' and color or P.text);
    local tw, th = measure(label, font, size);
    local iw = (icon_name and F.has_icons) and (th + (label ~= '' and 6 or 0)) or 0;
    local sx = x + (w - tw - iw) / 2;
    if (iw > 0) then icon(dl, sx + th / 2, y + h / 2, icon_name, fg, size); end
    if (label ~= '') then text(dl, sx + iw, y + (h - th) / 2, label, fg, font, size); end
    return pressed, hovered;
end

-- Width a button needs for its label (and icon).
function K.button_width(label, icon_name, font, size)
    local tw, th = measure(label, font or F.semi, size or T.small);
    local iw = (icon_name and F.has_icons) and (th + (label ~= '' and 6 or 0)) or 0;
    return tw + iw + 24;
end

-- A round icon button; falls back to a letter when icons are missing.
function K.icon_button(dl, key, x, y, size, name, color, tip, fallback)
    imgui.SetCursorScreenPos({ x, y });
    local pressed, hovered, hv = hit(key, size, size);
    if (hv > 0.01) then
        dl:AddCircleFilled({ x + size / 2, y + size / 2 }, size / 2, u32(P.text, 0.08 * hv), 24);
    end
    local col = mix(color or P.dim, P.text, hv);
    if (not icon(dl, x + size / 2, y + size / 2, name, col, T.h2)) then
        K.text_center(dl, x, y + size / 2, size, fallback or '?', col, F.bold, T.h2);
    end
    if (hovered and tip) then
        push_font(F.text, T.small);
        imgui.SetTooltip(tip);
        imgui.PopFont();
    end
    return pressed;
end

-- An on/off chip. Returns pressed, width.
function K.chip_width(label)
    return measure(label, F.disp, T.small) + (F.has_icons and 40 or 24);
end
function K.chip(dl, key, x, y, label, on, color, icon_on, icon_off)
    local h = 24;
    local w = K.chip_width(label);
    imgui.SetCursorScreenPos({ x, y });
    local pressed, _, hv = hit(key, w, h);
    color = color or P.accent;
    if (on) then
        dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(color, 0.28), 9);
        dl:AddRect({ x, y }, { x + w, y + h }, u32(color, 0.95), 9, 0, 1);
    else
        dl:AddRectFilled({ x, y }, { x + w, y + h }, u32(color, 0.05 + 0.1 * hv), 9);
        dl:AddRect({ x, y }, { x + w, y + h }, u32(color, 0.22 + 0.4 * hv), 9, 0, 1);
    end
    local fg = on and color or mix(color, P.dim, 0.45);
    local lx = x + 12;
    if (icon(dl, x + 17, y + h / 2, on and (icon_on or 'square-check') or (icon_off or 'square'), fg, T.tiny)) then
        lx = x + 30;
    end
    K.text_mid(dl, lx, y + h / 2, label, fg, F.disp, T.small);
    return pressed, w;
end

-------------------------------------------------------------------------------
-- ImGui style for the window and its children.
-------------------------------------------------------------------------------
local COLORS = 0;
function K.push_style()
    local list = {
        { ImGuiCol_Text, P.text }, { ImGuiCol_TextDisabled, P.dim }, { ImGuiCol_WindowBg, P.bg },
        { ImGuiCol_ChildBg, '#00000000' }, { ImGuiCol_PopupBg, P.glass }, { ImGuiCol_Border, P.line },
        { ImGuiCol_FrameBg, P.well }, { ImGuiCol_FrameBgHovered, mix(P.well, P.card_hi, 0.5) },
        { ImGuiCol_FrameBgActive, P.card_hi }, { ImGuiCol_ScrollbarBg, '#00000000' },
        { ImGuiCol_ScrollbarGrab, P.line }, { ImGuiCol_ScrollbarGrabHovered, mix(P.line, P.accent, 0.4) },
        { ImGuiCol_ScrollbarGrabActive, P.accent }, { ImGuiCol_CheckMark, P.cyan },
        { ImGuiCol_Button, P.card }, { ImGuiCol_ButtonHovered, P.card_hi }, { ImGuiCol_ButtonActive, P.card_hi },
        { ImGuiCol_Header, mix(P.card_hi, P.accent, 0.25) }, { ImGuiCol_HeaderHovered, mix(P.card_hi, P.accent, 0.35) },
        { ImGuiCol_HeaderActive, mix(P.card_hi, P.accent, 0.45) }, { ImGuiCol_Separator, P.line },
        { ImGuiCol_ResizeGrip, '#00000000' }, { ImGuiCol_ResizeGripHovered, P.accent },
        { ImGuiCol_ResizeGripActive, P.cyan }, { ImGuiCol_TextSelectedBg, mix(P.accent, P.bg, 0.5) },
    };
    COLORS = 0;
    for _, e in ipairs(list) do
        if (e[1] ~= nil) then
            imgui.PushStyleColor(e[1], rgba(e[2]));
            COLORS = COLORS + 1;
        end
    end
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });
    imgui.PushStyleVar(ImGuiStyleVar_WindowRounding, 16);
    imgui.PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0);
    imgui.PushStyleVar(ImGuiStyleVar_ChildRounding, 10);
    imgui.PushStyleVar(ImGuiStyleVar_PopupRounding, 10);
    imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 12, 7 });
    imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 9);
    imgui.PushStyleVar(ImGuiStyleVar_ItemSpacing, { 8, 6 });
    imgui.PushStyleVar(ImGuiStyleVar_ScrollbarSize, 8);
    imgui.PushStyleVar(ImGuiStyleVar_ScrollbarRounding, 8);
    imgui.PushStyleVar(ImGuiStyleVar_GrabRounding, 8);
end

function K.pop_style()
    imgui.PopStyleVar(11);
    imgui.PopStyleColor(COLORS);
end

-- Text inside a child window, wrapped, in a font and colour.
function K.wrapped(str, color, font, size)
    push_font(font, size);
    imgui.PushStyleColor(ImGuiCol_Text, rgba(color or P.text));
    imgui.TextWrapped(str);
    imgui.PopStyleColor();
    imgui.PopFont();
end

return K;
