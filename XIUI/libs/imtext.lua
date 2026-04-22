--[[
    ImGui Text Rendering Library
    Shared text drawing and measurement for modules migrated from GDI fonts.
    Preloads a fixed set of known fonts outside the render loop, then switches
    between cached handles during rendering. This preserves font-family support
    without mutating ImGui's font atlas during d3d_present.

    Usage:
        local imtext = require('libs.imtext');
        imtext.SetConfigFromSettings(settings.font_settings);
        local w, h = imtext.Measure('Hello', 14);
        imtext.Draw(drawList, 'Hello', x, y, 0xFFFFFFFF, 14);
]]

require('common');
local imgui = require('imgui');

local M = {};

-- GDI visual parity offsets (ImGui fonts render smaller than GDI at same size)
local GDI_SIZE_OFFSET = 2;
local GDI_OUTLINE_OFFSET = -1;

local FONT_LOAD_SIZE = 20.0;

local fontCache = {};
local activeFont = nil;
local activeFontKey = '';
local outlineWidth = 2;

local cachedLineHeight = 0;
local lineHeightFrame = -1;
local cachedOutlineCol = nil;

-- Multi-entry color cache keyed by ARGB integer
local colorCache = {};
local measureCache = {};
local DEFAULT_FONT_KEY = '__default';

local pos = {0, 0};

local fontFamilyToFile = {
    tahoma = { regular = 'tahoma.ttf', bold = 'tahomabd.ttf' },
    arial = { regular = 'arial.ttf', bold = 'arialbd.ttf' },
    calibri = { regular = 'calibri.ttf', bold = 'calibrib.ttf' },
    consolas = { regular = 'consola.ttf', bold = 'consolab.ttf' },
    ['courier new'] = { regular = 'cour.ttf', bold = 'courbd.ttf' },
    georgia = { regular = 'georgia.ttf', bold = 'georgiab.ttf' },
    lucida = { regular = 'lucon.ttf', bold = 'lucon.ttf' },
    ['lucida console'] = { regular = 'lucon.ttf', bold = 'lucon.ttf' },
    ['microsoft sans serif'] = { regular = 'micross.ttf', bold = 'micross.ttf' },
    segoeui = { regular = 'segoeui.ttf', bold = 'segoeuib.ttf' },
    ['segoe ui'] = { regular = 'segoeui.ttf', bold = 'segoeuib.ttf' },
    trebuchet = { regular = 'trebuc.ttf', bold = 'trebucbd.ttf' },
    ['trebuchet ms'] = { regular = 'trebuc.ttf', bold = 'trebucbd.ttf' },
    verdana = { regular = 'verdana.ttf', bold = 'verdanab.ttf' },
    ['times new roman'] = { regular = 'times.ttf', bold = 'timesbd.ttf' },
};

local knownFontFamilies = {
    'Arial',
    'Calibri',
    'Consolas',
    'Courier New',
    'Georgia',
    'Lucida Console',
    'Microsoft Sans Serif',
    'Segoe UI',
    'Tahoma',
    'Times New Roman',
    'Trebuchet MS',
    'Verdana',
};

local function normalizeText(text)
    if text == nil then return ''; end
    text = tostring(text);
    if text:find('\0', 1, true) then
        text = text:gsub('%z', '');
    end
    return text;
end

local function normalizeFamily(fontFamily)
    return tostring(fontFamily or 'Tahoma'):lower():gsub('^%s+', ''):gsub('%s+$', '');
end

local function getFontKey(fontFamily, isBold)
    return string.format('%s:%s', normalizeFamily(fontFamily), isBold and 'bold' or 'regular');
end

local function resolveFontPath(fontFamily, isBold)
    local key = normalizeFamily(fontFamily);
    local variant = isBold and 'bold' or 'regular';
    local mapping = fontFamilyToFile[key];
    local fileName = mapping and mapping[variant] or (key .. '.ttf');
    return 'C:\\Windows\\Fonts\\' .. fileName;
end

local function preloadFont(fontFamily, isBold)
    local fontKey = getFontKey(fontFamily, isBold);
    if fontCache[fontKey] ~= nil then
        return fontCache[fontKey] or nil;
    end

    local path = resolveFontPath(fontFamily, isBold);
    local ok, result = pcall(function()
        return imgui.AddFontFromFileTTF(path, FONT_LOAD_SIZE);
    end);
    if ok and result then
        fontCache[fontKey] = result;
        return result;
    end

    fontCache[fontKey] = false;
    print(string.format('[XIUI] Failed to preload font: %s (%s)', fontKey, path));
    return nil;
end

local function getLineHeight()
    local now = os.clock();
    if now - lineHeightFrame < 0.001 then return cachedLineHeight; end
    lineHeightFrame = now;
    cachedLineHeight = imgui.GetTextLineHeight();
    return cachedLineHeight;
end

local function getOutlineCol()
    if cachedOutlineCol then return cachedOutlineCol; end
    cachedOutlineCol = imgui.GetColorU32({0, 0, 0, 1});
    return cachedOutlineCol;
end

local function argbToU32(argb)
    if not argb then return 0xFFFFFFFF; end
    local cached = colorCache[argb];
    if cached then return cached; end
    cached = imgui.GetColorU32(ARGBToImGui(argb));
    colorCache[argb] = cached;
    return cached;
end

local function getEffectiveFontKey()
    return activeFontKey ~= '' and activeFontKey or DEFAULT_FONT_KEY;
end

local function getMeasureCacheKey(text, fontSize)
    return string.format('%s|%s|%s', getEffectiveFontKey(), tostring(fontSize or 'default'), text);
end

function M.GetFont()
    return activeFont or imgui.GetFont();
end

function M.GetActiveFontKey()
    return getEffectiveFontKey();
end

function M.PreloadFontFamily(fontFamily)
    preloadFont(fontFamily, false);
    preloadFont(fontFamily, true);
end

function M.PreloadAvailableFonts()
    for _, family in ipairs(knownFontFamilies) do
        M.PreloadFontFamily(family);
    end
end

--- Configure the text renderer from individual parameters.
--- @param fontFamily string Font family name (e.g. 'Tahoma')
--- @param isBold boolean Whether to use bold variant
--- @param ow number Outline width in pixels
function M.SetConfig(fontFamily, isBold, ow)
    local fontKey = getFontKey(fontFamily, isBold);
    local cachedFont = fontCache[fontKey];
    if cachedFont and cachedFont ~= false then
        activeFont = cachedFont;
        activeFontKey = fontKey;
    else
        activeFont = nil;
        activeFontKey = '';
    end
    outlineWidth = math.max(0, (ow or 2) + GDI_OUTLINE_OFFSET);
end

--- Apply font settings from a font_settings table (as used by gAdjustedSettings).
--- @param fontSettings table with font_family, font_flags, outline_width
function M.SetConfigFromSettings(fontSettings)
    if not fontSettings then return; end
    local family = fontSettings.font_family or 'Tahoma';
    local flags = fontSettings.font_flags or 0;
    local isBold = bit.band(flags, 1) ~= 0;
    local ow = fontSettings.outline_width or 2;
    M.SetConfig(family, isBold, ow);
end

--- Reset font state (call on settings change to force font reload).
function M.Reset()
    activeFont = nil;
    activeFontKey = '';
    cachedOutlineCol = nil;
    lineHeightFrame = -1;
    colorCache = {};
    measureCache = {};
end

--- Measure text width and height at the given font size.
--- @param text string
--- @param fontSize number|nil Pixel size (nil uses ImGui default)
--- @return number width, number height
function M.Measure(text, fontSize)
    text = normalizeText(text);
    if text == '' then return 0, 0; end
    if fontSize then fontSize = fontSize + GDI_SIZE_OFFSET; end

    local cacheKey = getMeasureCacheKey(text, fontSize);
    local cached = measureCache[cacheKey];
    if cached then
        return cached[1], cached[2];
    end

    local font = activeFont;
    if font and fontSize then
        local pushOk = pcall(imgui.PushFont, font);
        if pushOk then
            local lineH = imgui.GetTextLineHeight();
            local w = imgui.CalcTextSize(text);
            imgui.PopFont();
            if lineH > 0 then
                local scale = fontSize / lineH;
                local width = w * scale;
                measureCache[cacheKey] = { width, fontSize };
                return width, fontSize;
            end
        end
    end

    local defaultHeight = getLineHeight();
    if fontSize and defaultHeight > 0 then
        local scale = fontSize / defaultHeight;
        local width = imgui.CalcTextSize(text) * scale;
        measureCache[cacheKey] = { width, fontSize };
        return width, fontSize;
    end
    local width = imgui.CalcTextSize(text);
    measureCache[cacheKey] = { width, defaultHeight };
    return width, defaultHeight;
end

--- Draw outlined text on an ImGui draw list.
--- @param drawList userdata ImGui draw list
--- @param text string
--- @param x number Screen X position
--- @param y number Screen Y position
--- @param argbColor number ARGB color (e.g. 0xFFFFFFFF)
--- @param fontSize number|nil Pixel size (nil uses ImGui default)
function M.Draw(drawList, text, x, y, argbColor, fontSize)
    text = normalizeText(text);
    if not drawList or text == '' then return; end
    if fontSize then fontSize = fontSize + GDI_SIZE_OFFSET; end
    local font = activeFont;
    local col = argbToU32(argbColor);
    local ow = outlineWidth;
    if ow > 0 then
        local outlineCol = getOutlineCol();
        if fontSize and font then
            pos[1] = x - ow; pos[2] = y;
            drawList:AddText(font, fontSize, pos, outlineCol, text);
            pos[1] = x + ow;
            drawList:AddText(font, fontSize, pos, outlineCol, text);
            pos[1] = x; pos[2] = y - ow;
            drawList:AddText(font, fontSize, pos, outlineCol, text);
            pos[2] = y + ow;
            drawList:AddText(font, fontSize, pos, outlineCol, text);
        else
            pos[1] = x - ow; pos[2] = y;
            drawList:AddText(pos, outlineCol, text);
            pos[1] = x + ow;
            drawList:AddText(pos, outlineCol, text);
            pos[1] = x; pos[2] = y - ow;
            drawList:AddText(pos, outlineCol, text);
            pos[2] = y + ow;
            drawList:AddText(pos, outlineCol, text);
        end
    end
    pos[1] = x; pos[2] = y;
    if fontSize and font then
        drawList:AddText(font, fontSize, pos, col, text);
    else
        drawList:AddText(pos, col, text);
    end
end

--- Draw text without outline.
--- @param drawList userdata
--- @param text string
--- @param x number
--- @param y number
--- @param argbColor number ARGB color
--- @param fontSize number|nil
function M.DrawSimple(drawList, text, x, y, argbColor, fontSize)
    text = normalizeText(text);
    if not drawList or text == '' then return; end
    if fontSize then fontSize = fontSize + GDI_SIZE_OFFSET; end
    local font = activeFont;
    local col = argbToU32(argbColor);
    pos[1] = x; pos[2] = y;
    if fontSize and font then
        drawList:AddText(font, fontSize, pos, col, text);
    else
        drawList:AddText(pos, col, text);
    end
end

return M;
