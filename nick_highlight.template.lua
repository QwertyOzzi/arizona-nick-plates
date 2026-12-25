-- Copyright (c) 2026 Zagomez (QwertyOzzi). Лицензия MIT: https://github.com/QwertyOzzi/arizona-nick-plates

script_name('NickHighlight')
script_author('Zagomez')
script_version('2.1')

local sampev = require 'samp.events'
local ffi = require 'ffi'
local bit = require 'bit'

-- ===== НАСТРОЙКИ =====
local MY_NICK    = 'Gomez_Addams' -- кто подсвечен при первом запуске, дальше список живёт в меню
local COMMAND    = '/plashka'     -- команда, которая открывает и закрывает меню
local PATCH_CHAT = true           -- false = не трогать память чата: ники красятся просто цветом

-- Готовые стили для меню. Можно менять и дописывать свои, порядок такой:
-- эффект, скорость в процентах (0 = стоит на месте), буквы, от 1 до 6 цветов.
--   эффекты: flow = перелив, aurora = свечение, heat = волны, beam = блик
--   буквы:   outline = белые с обводкой, white = белые, black = чёрные
local PRESETS = {
    { 'Радуга', 'flow 100 outline FF0000 FF00FF 0000FF 00FFFF 00FF00 FFFF00' },
    { 'Неон',   'flow 80 outline FF2BD6 5B2BFF 00E5FF' },
    { 'Закат',  'flow 70 outline FF3D6E FF8A3D FFD23D' },
    { 'Призма', 'flow 60 outline 07070F 07070F FF4F9A FFD45A 4FFFE0 4F6BFF' },
    { 'Аврора', 'aurora 100 outline 0B1030 7B2BFF 00E5FF FF2BD6' },
    { 'Космос', 'aurora 90 outline 1A0024 FF2BD6 8A2BFF FF7A3D' },
    { 'Лайм',   'aurora 100 outline 0E1A00 C6FF00 7B2BFF 00FFA3' },
    { 'Луч',    'beam 100 outline 050A2A 16248F FFFFFF 5C7CFF' },
    { 'Термо',  'heat 100 outline 14104A 1B3BFF 19E3FF FFE14A FF6A00 FF1E1E' },
    { 'Лава',   'heat 90 outline 2A0400 A01400 FF3D00 FFB300 FFF0B0' },
    { 'Лёд',    'heat 90 outline 001A4D 0353A4 00B4D8 CAF0F8' },
    { 'Сталь',  'beam 70 outline 4A5462 A9B4C4 FFFFFF DDE6F5' },
    { 'Сакура', 'flow 0 black FBC2EB A6C1EE' },
    { 'Золото', 'beam 80 black E0A100 FFD95A FFFFFF FFF3B0' },
    { 'Мята',   'flow 60 black 43E97B 38F9D7' },
    { 'Небо',   'flow 60 outline 4F8CFE 00D2FE' },
}
-- =====================

-- speed: сколько кругов в секунду проходит эффект при скорости 100%
local EFFECTS = {
    { id = 'flow',   speed = 0.25, name = 'Перелив',  hint = 'цвета бегут по кругу' },
    { id = 'aurora', speed = 0.16, name = 'Свечение', hint = 'первый цвет фон, остальные светятся' },
    { id = 'heat',   speed = 0.15, name = 'Волны',    hint = 'от холодного цвета к горячему' },
    { id = 'beam',   speed = 0.35, name = 'Блик',     hint = 'два цвета фона, луч и его ореол' },
}
local LETTERS = {
    { id = 'outline', name = 'С обводкой' },
    { id = 'white',   name = 'Белые' },
    { id = 'black',   name = 'Чёрные' },
}
local MAX_NICKS, MAX_COLORS = 64, 6

-- Форма у всех плашек общая, в пикселях: скругление, отступы по бокам от ника,
-- сдвиг ника вправо и вниз от середины. Минус значит влево и вверх.
local SHAPE = { round = 4, pad = 3, x = 0, y = 0 }
local LIMIT = { round = 10, pad = 20, y = 5 }
local CENTER = -2 -- сам чат ставит буквы на 2 пикселя ниже середины плашки

ffi.cdef [[
    void* __stdcall GetModuleHandleA(const char* name);
    void* __stdcall VirtualAlloc(void* address, unsigned long size, unsigned long type, unsigned long protect);
    int __stdcall VirtualProtect(void* address, unsigned long size, unsigned long protect, unsigned long* old);
    unsigned long __stdcall GetTickCount(void);

    typedef struct { uint32_t effect, count, color[6]; float speed; uint32_t text, outline; } nh_style;
    typedef struct { char name[28]; uint32_t on; nh_style style; uint32_t stamp, grid[100]; } nh_nick;
    typedef struct { uint32_t text, reserve, tick; float round, pad, x, y; uint32_t count; nh_nick nick[64]; } nh_shared;
    typedef void (__cdecl *nh_colors)(nh_nick* nick, uint32_t now);
    typedef void (__cdecl *nh_fill)(const nh_nick* nick, void* vertices, uint16_t* indices, uint32_t first,
        const void* uv, float x0, float y0, float x1, float y1, float round, uint32_t swap);
]]

local function say(text)
    sampAddChatMessage('[NickHighlight] ' .. text, -1)
end

----------------------------------------------------------- список ников и стили

local FILE = getWorkingDirectory() .. '\\config\\nick_highlight_list.txt'
local nicks = {} -- { name = 'Nick_Name', on = true, style = {...} }
local shape = { round = SHAPE.round, pad = SHAPE.pad, x = SHAPE.x, y = SHAPE.y }

local function clamp(value, low, high)
    return math.max(low, math.min(value, high))
end

-- Дальше отступа ник не двигаем, иначе он вылезет за плашку.
local function setShape(round, pad, x, y)
    shape.round, shape.pad = clamp(round, 0, LIMIT.round), clamp(pad, 0, LIMIT.pad)
    shape.x, shape.y = clamp(x, -shape.pad, shape.pad), clamp(y, -LIMIT.y, LIMIT.y)
end

local function byId(list, id)
    for i, item in ipairs(list) do
        if item.id == id then return i end
    end
end

-- 'flow 100 outline FF0000 00FF00' <-> таблица
local function parseStyle(text)
    local effect, speed, letters, rest = text:match('^%s*(%a+)%s+(%d+)%s+(%a+)%s+(.+)$')
    local style = { effect = byId(EFFECTS, effect), speed = tonumber(speed), letters = byId(LETTERS, letters), colors = {} }
    for hex in (rest or ''):gmatch('%f[%x]%x%x%x%x%x%x%f[^%x]') do
        if #style.colors < MAX_COLORS then table.insert(style.colors, hex:upper()) end
    end
    return style.effect and style.letters and #style.colors > 0 and style or nil
end

local function styleText(style)
    return ('%s %d %s %s'):format(EFFECTS[style.effect].id, style.speed, LETTERS[style.letters].id,
        table.concat(style.colors, ' '))
end

-- Стиль с опечаткой пропускаем, остальные работают.
local presets = {}
for i, item in ipairs(PRESETS) do
    local style = parseStyle(item[2])
    if style then
        table.insert(presets, { name = item[1], style = style })
    else
        print('preset ' .. i .. ' is written with a mistake and skipped')
    end
end

-- копия готового стиля: её можно менять, не трогая сам пресет
local function presetStyle(i)
    return parseStyle(styleText(presets[(i - 1) % #presets + 1].style))
end

local function validNick(name)
    return #name >= 3 and #name <= 24 and name:find('^[%w_%.%[%]%(%)%$=]+$') ~= nil
end

local function findNick(name)
    for i, nick in ipairs(nicks) do
        if nick.name == name then return i end
    end
end

local function loadNicks()
    local file = io.open(FILE, 'r')
    if not file then
        nicks = { { name = MY_NICK, on = true, style = presetStyle(1) } }
        return
    end
    for line in file:lines() do
        local round, pad, x, y = line:match('^%s*shape%s+(%d+)%s+(%d+)%s+(%-?%d+)%s+(%-?%d+)')
        if round then setShape(tonumber(round), tonumber(pad), tonumber(x), tonumber(y)) end

        local name, on, style = line:match('^%s*(%S+)%s+(%a+)%s+(.+)$')
        if name and validNick(name) and not findNick(name) and #nicks < MAX_NICKS then
            table.insert(nicks, { name = name, on = on == 'on', style = parseStyle(style) or presetStyle(1) })
        end
    end
    file:close()
end

local function saveNicks()
    local folder = getWorkingDirectory() .. '\\config'
    if not doesDirectoryExist(folder) then createDirectory(folder) end
    local file = io.open(FILE, 'w')
    if not file then return end
    file:write(('shape %d %d %d %d\n'):format(shape.round, shape.pad, shape.x, shape.y))
    for _, nick in ipairs(nicks) do
        file:write(nick.name, nick.on and ' on ' or ' off ', styleText(nick.style), '\n')
    end
    file:close()
end

------------------------------------------------------------------- машинный код

-- Поиск ников и рисование плашек идут внутри чата, без Lua: ни на каждое сообщение,
-- ни на каждый кадр скрипт не просыпается. Код собран из plashka_native.c, сами байты
-- лежат в конце файла. Меню рисует превью этими же функциями.
local NATIVE, OFFSET
local native

local function loadNative()
    local body = NATIVE:gsub('%s+', ''):gsub('%x%x', function(hex) return string.char(tonumber(hex, 16)) end)
    local memory = ffi.C.VirtualAlloc(nil, OFFSET.shared + ffi.sizeof('nh_shared'), 0x3000, 0x40)
    if memory == nil then return end
    memory = ffi.cast('uint8_t*', memory)
    ffi.copy(memory, body, #body)
    native = {
        memory = memory,
        shared = ffi.cast('nh_shared*', memory + OFFSET.shared),
        colors = ffi.cast('nh_colors', memory + OFFSET.colors),
        fill   = ffi.cast('nh_fill', memory + OFFSET.fill),
    }
end

local function putStyle(target, style)
    local white = LETTERS[style.letters].id ~= 'black'
    target.style.effect = style.effect - 1
    target.style.count = #style.colors
    for i, hex in ipairs(style.colors) do target.style.color[i - 1] = tonumber(hex, 16) end
    target.style.speed = style.speed / 100 * EFFECTS[style.effect].speed
    target.style.text = white and 0xFFFFFFFF or 0xFF000000
    target.style.outline = LETTERS[style.letters].id == 'outline' and 1 or 0
    target.stamp = 0xFFFFFFFF -- пересчитать цвета
end

-- Передаёт чату форму и список. Плашки, которые уже в чате, меняются сразу.
local function applyNicks()
    if not native then return end
    native.shared.round, native.shared.pad = shape.round, shape.pad
    native.shared.x, native.shared.y = shape.x, shape.y + CENTER
    for i, nick in ipairs(nicks) do
        local target = native.shared.nick[i - 1]
        ffi.copy(target.name, nick.name)
        target.on = nick.on and 1 or 0
        putStyle(target, nick.style)
    end
    native.shared.count = #nicks
end

------------------------------------------------------- правки чата в памяти

-- Чат сам ищет в каждой строке '@' + твой ник и рисует плашку. Правка поиска добавляет
-- ники из списка без '@', поэтому работает во всех чатах: неважно, пришла строка обычным
-- сообщением, пакетом Аризоны или от другого скрипта. Сами строки не меняются.
-- Настоящее упоминание начинается с '@', его чат рисует сам, родной золотой плашкой.
local undo = {}
local patched = false

local function write(address, bytes)
    local old = ffi.new('unsigned long[1]')
    if ffi.C.VirtualProtect(address, #bytes, 0x40, old) == 0 then return end
    ffi.copy(address, bytes, #bytes)
    ffi.C.VirtualProtect(address, #bytes, old[0], old)
end

local function patch(address, bytes)
    undo[#undo + 1] = { address, ffi.string(address, #bytes) }
    write(address, bytes)
end

-- Каждое место ищем по байтам. Если после обновления чата хоть одного нет или оно
-- не единственное, не меняем ничего. Файл _chat.asi не трогаем, при выгрузке всё возвращаем.
local function patchChat(module)
    local base = ffi.cast('uint8_t*', module)
    local header = base + ffi.cast('uint32_t*', base + 0x3C)[0]
    local start = base + ffi.cast('uint32_t*', header + 0x2C)[0]
    local code = ffi.string(start, ffi.cast('uint32_t*', header + 0x1C)[0])

    local function only(bytes)
        local at = code:find(bytes, 1, true)
        if at and not code:find(bytes, at + 1, true) then return at end
    end
    local function after(from, distance, bytes)
        local at = from and code:find(bytes, from, true)
        if at and at - from <= distance then return at end
    end

    -- рисование плашки: прямоугольник, буквы и функция, которая выделяет место под вершины
    local rect    = only('\x68\x00\xE0\xFF\xFF\x50\x8D\x45\xF8\x50\xE8')
    local this    = after(rect, 15, '\x8B\x4E\x14\x83\xC6\x04')
    local color   = after(this, 0x60, '\x68\x00\x00\x00\xFF\x50\x8B\x45\x08\x51')
    local label   = after(color, 0x30, '\xC7\x04\x24\x00\x00\x00\x00\xFF\x70\x08\xE8')
    local reserve = only('\x55\x8B\xEC\x83\xEC\x28\x53\x8B\xD9\x56\x57\x8B\x43\x28\x03\x45\x0C\x3D\x00\x00\x01\x00')

    -- поиск упоминаний в строке: позиция, длина, отделение текста до ника, вырезание плашки
    local search   = only('\x8D\x34\x02\x03\xC1\x6A\x40\x56\x50\xE8')
    local found    = after(search, 14, '\x3B\xC6\x0F\x84')
    local position = after(found, 0x20, '\x2B\x45\xA0\x89\x45\x94\x83\xF8\xFF')
    local length   = after(position, 0x100, '\x8D\x72\x01\x89\x75\xA0\x84\xC0\x0F\x84')
    local split    = after(length, 0x20, '\x8B\x4D\x94\x8B\x55\x9C\x2B\xCA\x0F\x84')
    local cut      = after(split, 0x200, '\x8B\x4D\x94\x0F\x57\xC0\x8B\x55\xA0')

    -- ширина плашки: чат спрашивает её, когда меряет строку
    local width   = only('\x83\x7E\x18\x0F\x8B\x80\x84\x00\x00\x00\x8B\x40\x3C\x8B\x48\x08\x8D\x46\x04')
    local measure = width and code:sub(width - 14, width - 5) == '\x55\x8B\xEC\x83\xEC\x08\x56\x8B\xF1\xE8' and width - 14
    if not (label and reserve and cut and measure) then return end

    -- переходы записаны как расстояние от следующей команды
    local function address(at) return start + at - 1 end
    local function target(from) return from + 4 + ffi.cast('int32_t*', from)[0] end
    local function jump(from, to) return ffi.string(ffi.new('int32_t[1]', to - (from + 4)), 4) end
    local function number(pointer) return tonumber(ffi.cast('uintptr_t', pointer)) end

    local rectCall, labelCall = address(rect + 11), address(label + 11)
    local links = {
        rect = target(rectCall), text = target(labelCall),
        found = address(found), split = address(split), none = target(address(found + 4)),
        measure = address(measure + 6),
    }
    for name, to in pairs(links) do
        local from = native.memory + OFFSET['link_' .. name]
        ffi.copy(from, jump(from, to), 4)
    end
    native.shared.text = number(target(labelCall))
    native.shared.reserve = number(address(reserve))
    native.shared.tick = number(ffi.C.GetTickCount)

    patch(rectCall, jump(rectCall, native.memory + OFFSET.stub_rect))
    patch(labelCall, jump(labelCall, native.memory + OFFSET.stub_label))
    patch(address(search), '\xE9' .. jump(address(search) + 1, native.memory + OFFSET.stub_find))
    patch(address(measure), '\xE9' .. jump(address(measure) + 1, native.memory + OFFSET.stub_measure))
    patched = true
end

local function chatModule()
    local module = ffi.C.GetModuleHandleA('_chat.asi')
    if module ~= nil then return module end
end

------------------------------------------------- запасной путь: сообщения SA-MP

-- Нужен, только если правки чата не встали. Видит не все строки: рация, например,
-- может приходить отдельным пакетом Аризоны.

-- После текста сервер может дописать ещё байты: чат Аризоны берёт из них номер вкладки.
-- SAMP.Lua о них не знает и при замене строки теряет, поэтому переносим их сами.
sampev.INTERFACE.BitStreamIO.tail = {
    read = function(bs)
        local bytes = {}
        while raknetBitStreamGetNumberOfUnreadBits(bs) >= 8 do
            bytes[#bytes + 1] = raknetBitStreamReadInt8(bs)
        end
        return bytes
    end,
    write = function(bs, bytes)
        for _, byte in ipairs(bytes) do raknetBitStreamWriteInt8(bs, byte) end
    end
}
sampev.INTERFACE.INCOMING_RPCS[93] = {
    'onServerMessage', { color = 'int32' }, { text = 'string32' }, { tail = 'tail' }
}

-- самый сочный цвет стиля: им красим ник, когда плашки нет
local function mainColor(style)
    local best, result = -1, nil
    for _, hex in ipairs(style.colors) do
        local r, g, b = hex:match('(%x%x)(%x%x)(%x%x)')
        r, g, b = tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
        local juice = math.max(r, g, b) - math.min(r, g, b)
        if juice > best then best, result = juice, hex end
    end
    return result
end

-- Красит ник тегами. Цвет до ника запоминаем и возвращаем после него.
local function paint(color, text, nick, limit)
    local word = '%f[%w_@]' .. nick.name:gsub('%p', '%%%0') .. '%f[^%w_]'
    local tag = '{' .. mainColor(nick.style) .. '}'
    local room = limit - #text -- сколько символов ещё влезет
    local current = ('%06X'):format(bit.rshift(color, 8)) -- цвет строки, RGBA -> RRGGBB
    local result, pos = '', 1

    while true do
        local from, to = text:find(word, pos)
        if not from then break end

        local before = text:sub(pos, from - 1)
        for hex in before:gmatch('{(%x%x%x%x%x%x)}') do current = hex end

        local back = '{' .. current .. '}'
        if to == #text or text:find('^{%x%x%x%x%x%x}', to + 1) then back = '' end

        if #tag + #back > room then break end
        room = room - #tag - #back

        result = result .. before .. tag .. nick.name .. back
        pos = to + 1
    end

    return result .. text:sub(pos)
end

function sampev.onServerMessage(color, text, tail)
    if patched then return end
    -- у обычного чата SA-MP строка не длиннее 143 символов, у Аризоны предела нет
    local limit = chatModule() and math.huge or 143
    local result = text
    for _, nick in ipairs(nicks) do
        if nick.on and result:find(nick.name, 1, true) then result = paint(color, result, nick, limit) end
    end
    if result ~= text then return { color, result, tail } end
end

--------------------------------------------------------------------------- меню

-- Ник, @ник, ник[123] или просто ID игрока в сети.
local function readNick(text)
    local name = text:gsub('%s+', ''):gsub('^@', ''):gsub('%[%d+%]$', '')
    if name:find('^%d+$') then
        local id = tonumber(name)
        if id > 1003 or not sampIsPlayerConnected(id) then return nil, 'Игрока с таким ID нет в сети' end
        name = sampGetPlayerNickname(id)
    end
    if not validNick(name) then return nil, 'В нике только латиница, цифры и _, от 3 до 24 символов' end
    if findNick(name) then return nil, 'Этот ник уже в списке' end
    if #nicks >= MAX_NICKS then return nil, 'Больше ' .. MAX_NICKS .. ' ников не поместится' end
    return name
end

-- mimgui загружается только при первом открытии меню.
local function createMenu()
    local imgui = require 'mimgui'
    local Vec2, Vec4 = imgui.ImVec2, imgui.ImVec4

    local open = imgui.new.bool(false)
    local input = imgui.new.char[64]()
    local edit = ffi.new('float[6][3]')              -- цвета выбранного ника в виде, удобном ImGui
    local samples = ffi.new('nh_nick[?]', #presets)  -- превью готовых стилей
    local selected, problem, changed = 1, nil, false
    local bigFont
    local S = 1                                      -- масштаб экрана
    local COLUMN = 96                                -- отсюда начинаются поля справа от подписей

    for i, preset in ipairs(presets) do putStyle(samples[i - 1], preset.style) end

    local function rgb(hex)
        return Vec4(tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255, 1)
    end
    local WINDOW, PANEL, FIELD, HOVER = rgb '17181D', rgb '202229', rgb '2E313B', rgb '3A3E4A'
    local ACCENT, TEXT, MUTED, RED = rgb '3D7BFF', rgb 'F1F3F7', rgb '8A91A1', rgb 'FF6B6B'
    local WHITE, BLACK = 0xFFFFFFFF, 0xFF000000

    imgui.OnInitialize(function()
        local fonts = imgui.GetIO().Fonts
        local scale = imgui.GetDpiScale and imgui.GetDpiScale() or 1
        bigFont = fonts:AddFontFromFileTTF(getFolderPath(0x14) .. '\\trebucbd.ttf', math.floor(22 * scale), nil,
            fonts:GetGlyphRangesCyrillic())

        local style, colors = imgui.GetStyle(), imgui.GetStyle().Colors
        style.WindowPadding, style.FramePadding = Vec2(14, 14), Vec2(9, 7)
        style.ItemSpacing, style.ItemInnerSpacing = Vec2(6, 8), Vec2(6, 6)
        style.WindowRounding, style.ChildRounding, style.PopupRounding = 12, 10, 10
        style.FrameRounding, style.GrabRounding, style.ScrollbarRounding = 7, 7, 7
        style.WindowBorderSize, style.ChildBorderSize, style.FrameBorderSize = 0, 0, 0
        style.ScrollbarSize, style.GrabMinSize = 8, 16
        colors[imgui.Col.Text], colors[imgui.Col.TextDisabled] = TEXT, MUTED
        colors[imgui.Col.WindowBg], colors[imgui.Col.ChildBg], colors[imgui.Col.PopupBg] = WINDOW, PANEL, PANEL
        colors[imgui.Col.FrameBg], colors[imgui.Col.FrameBgHovered], colors[imgui.Col.FrameBgActive] = FIELD, HOVER, HOVER
        colors[imgui.Col.Button], colors[imgui.Col.ButtonHovered], colors[imgui.Col.ButtonActive] = FIELD, HOVER, HOVER
        colors[imgui.Col.SliderGrab], colors[imgui.Col.SliderGrabActive] = ACCENT, ACCENT
        colors[imgui.Col.TextSelectedBg], colors[imgui.Col.NavHighlight] = ACCENT, ACCENT
        colors[imgui.Col.ScrollbarBg], colors[imgui.Col.ScrollbarGrab] = Vec4(0, 0, 0, 0), HOVER
    end)

    -- Берёт стиль выбранного ника в поля меню.
    local function reload()
        local nick = nicks[selected]
        if not nick then return end
        for i, hex in ipairs(nick.style.colors) do
            local color = rgb(hex)
            edit[i - 1][0], edit[i - 1][1], edit[i - 1][2] = color.x, color.y, color.z
        end
    end

    local function select(i)
        selected = clamp(i, 1, math.max(1, #nicks))
        reload()
    end

    local function update()
        applyNicks()
        changed = true
    end

    local function add()
        local name, reason = readNick(ffi.string(input))
        problem = reason
        if not name then return end
        -- каждому новому другу следующий стиль из готовых, чтобы не путать
        table.insert(nicks, { name = name, on = true, style = presetStyle(#nicks + 1) })
        input[0] = 0
        select(#nicks)
        update()
    end

    -- та же функция, что рисует плашки в чате
    local function plate(list, sample, x0, y0, x1, y1, round)
        native.colors(sample, ffi.C.GetTickCount())
        list:PrimReserve(OFFSET.indices, OFFSET.vertices)
        native.fill(sample, list._VtxWritePtr, list._IdxWritePtr, list._VtxCurrentIdx, imgui.GetFontTexUvWhitePixel(),
            x0, y0, x1, y1, round, 1)
        list._VtxWritePtr = list._VtxWritePtr + OFFSET.vertices
        list._IdxWritePtr = list._IdxWritePtr + OFFSET.indices
        list._VtxCurrentIdx = list._VtxCurrentIdx + OFFSET.vertices
    end

    local function letters(list, font, x, y, text, style)
        local id, size = LETTERS[style.letters].id, font.FontSize * imgui.GetIO().FontGlobalScale
        x, y = math.floor(x), math.floor(y)
        if id == 'outline' then
            for i = -1, 1 do
                for j = -1, 1 do
                    if i ~= 0 or j ~= 0 then list:AddTextFontPtr(font, size, Vec2(x + i, y + j), BLACK, text) end
                end
            end
        end
        list:AddTextFontPtr(font, size, Vec2(x, y), id == 'black' and BLACK or WHITE, text)
    end

    local function color(value) return imgui.GetColorU32Vec4(value) end

    local function textAt(list, x, y, value, text) list:AddText(Vec2(math.floor(x), math.floor(y)), color(value), text) end

    local function button(name, width, active)
        if active then
            for _, item in ipairs { 'Button', 'ButtonHovered', 'ButtonActive' } do imgui.PushStyleColor(imgui.Col[item], ACCENT) end
        end
        local pressed = imgui.Button(name, Vec2(width, 28 * S))
        if active then imgui.PopStyleColor(3) end
        return pressed
    end

    -- ряд кнопок, из которых нажата одна
    local function choice(items, current, width)
        local step = (width - (#items - 1) * 6 * S) / #items
        for i, item in ipairs(items) do
            if i > 1 then imgui.SameLine(0, 6 * S) end
            if button(item.name, step, i == current) then current = i end
        end
        return current
    end

    -- Ползунок: тянем мышью, возвращает новое значение. Закрашен от нуля до бегунка.
    local function slider(name, value, low, high, width)
        local list, p = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
        local height, r = 18 * S, 7 * S
        imgui.InvisibleButton(name, Vec2(width, height))
        if imgui.IsItemActive() then
            local part = (imgui.GetIO().MousePos.x - p.x - r) / (width - r * 2)
            value = clamp(math.floor(low + part * (high - low) + 0.5), low, high)
        end

        local function place(number)
            return p.x + r + (high > low and (number - low) / (high - low) or 0.5) * (width - r * 2)
        end
        local x, zero, y = place(clamp(value, low, high)), place(clamp(0, low, high)), p.y + height / 2
        if low == 0 and high > 0 then zero = p.x end
        list:AddRectFilled(Vec2(p.x, y - 2 * S), Vec2(p.x + width, y + 2 * S), color(HOVER), 2 * S)
        list:AddRectFilled(Vec2(math.min(x, zero), y - 2 * S), Vec2(math.max(x, zero), y + 2 * S), color(ACCENT), 2 * S)
        list:AddCircleFilled(Vec2(x, y), r, WHITE, 24)
        return value
    end

    local function caption(text)
        imgui.AlignTextToFramePadding()
        imgui.TextColored(MUTED, text)
        imgui.SameLine(COLUMN * S)
    end

    local function drawHeader(width)
        imgui.PushFont(bigFont)
        imgui.Text('Плашки ников')
        imgui.PopFont()

        imgui.SameLine(width - 12 * S)
        local list, p = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
        if imgui.InvisibleButton('close', Vec2(26 * S, 26 * S)) then open[0] = false end
        local ink, r = color(imgui.IsItemHovered() and TEXT or MUTED), 5 * S
        local x, y = p.x + 13 * S, p.y + 13 * S
        list:AddLine(Vec2(x - r, y - r), Vec2(x + r, y + r), ink, 2 * S)
        list:AddLine(Vec2(x - r, y + r), Vec2(x + r, y - r), ink, 2 * S)
    end

    local function drawRow(i, nick)
        local width, height = imgui.GetContentRegionAvail().x, 34 * S
        local list, p = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
        imgui.PushIDInt(i)

        if imgui.InvisibleButton('row', Vec2(width - 42 * S, height)) then select(i) end
        local hovered = imgui.IsItemHovered()
        imgui.SameLine(0, 0)
        if imgui.InvisibleButton('switch', Vec2(42 * S, height)) then
            nick.on = not nick.on
            update()
        end
        if not imgui.IsItemVisible() then -- строка за краем списка
            imgui.PopID()
            return
        end

        if i == selected or hovered then
            list:AddRectFilled(p, Vec2(p.x + width, p.y + height), color(i == selected and HOVER or FIELD), 7 * S)
        end

        -- размеры как в чате: по этой строке видно форму плашки
        local size, side = imgui.CalcTextSize(nick.name), (shape.pad + 1) * S
        local x, y = p.x + 8 * S, math.floor(p.y + (height - size.y) / 2)
        list:PushClipRect(p, Vec2(p.x + width - 44 * S, p.y + height), true)
        if nick.on then
            plate(list, native.shared.nick[i - 1], x, y - 2, x + size.x + side * 2, y + size.y + 2, shape.round * S)
            letters(list, imgui.GetFont(), x + side + shape.x * S, y + shape.y * S, nick.name, nick.style)
        else
            textAt(list, x + side, y, MUTED, nick.name)
        end
        list:PopClipRect()

        local w, h = 28 * S, 16 * S
        local left, top = p.x + width - w - 8 * S, p.y + (height - h) / 2
        list:AddRectFilled(Vec2(left, top), Vec2(left + w, top + h), color(nick.on and ACCENT or i == selected and FIELD or HOVER), h / 2)
        list:AddCircleFilled(Vec2(left + (nick.on and w - h / 2 or h / 2), top + h / 2), h / 2 - 2 * S, WHITE, 16)
        imgui.PopID()
    end

    local function drawList(width)
        imgui.PushItemWidth(width - 34 * S)
        local entered = imgui.InputTextWithHint('##nick', 'Ник или ID', input, 64, imgui.InputTextFlags.EnterReturnsTrue)
        if imgui.IsItemEdited() then problem = nil end
        imgui.PopItemWidth()
        imgui.SameLine(0, 6 * S)
        if button('+', 28 * S) or entered then add() end

        local note, ink = 'Красит только новые сообщения', MUTED
        if problem then
            note, ink = problem, RED
        elseif not patched then
            note, ink = 'Плашки не встали: ники в чате красятся просто цветом', RED
        end
        local bottom = imgui.CalcTextSize(note, nil, false, width).y + 198 * S -- строка под списком и форма

        imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, Vec2(6 * S, 6 * S))
        imgui.PushStyleVarVec2(imgui.StyleVar.ItemSpacing, Vec2(0, 2 * S))
        imgui.BeginChild('nicks', Vec2(width, -bottom), false, imgui.WindowFlags.AlwaysUseWindowPadding)
        for i, nick in ipairs(nicks) do drawRow(i, nick) end
        imgui.EndChild()
        imgui.PopStyleVar(2)

        imgui.PushTextWrapPos(imgui.GetCursorPosX() + width)
        imgui.TextColored(ink, note)
        imgui.PopTextWrapPos()
    end

    local function drawShape(width)
        local list = imgui.GetWindowDrawList()
        local new = { round = shape.round, pad = shape.pad, x = shape.x, y = shape.y }

        local function row(name, title, low, high, text)
            local p = imgui.GetCursorScreenPos()
            imgui.Text(title)
            textAt(list, p.x + width - imgui.CalcTextSize(text).x, p.y, MUTED, text)
            new[name] = slider(name, new[name], low, high, width)
        end
        local function shift(value, less, more)
            return value == 0 and 'по центру' or (value < 0 and less or more) .. ' на ' .. math.abs(value)
        end

        imgui.Dummy(Vec2(0, 0))
        imgui.PushStyleVarVec2(imgui.StyleVar.ItemSpacing, Vec2(6 * S, 3 * S))
        row('round', 'Скругление', 0, LIMIT.round, shape.round == 0 and 'нет' or shape.round .. ' px')
        row('pad', 'Отступы по бокам', 0, LIMIT.pad, shape.pad == 0 and 'нет' or shape.pad .. ' px')
        row('x', 'Ник по ширине', -shape.pad, shape.pad, shape.pad == 0 and 'нужен отступ' or shift(shape.x, 'левее', 'правее'))
        row('y', 'Ник по высоте', -LIMIT.y, LIMIT.y, shift(shape.y, 'выше', 'ниже'))
        imgui.PopStyleVar()

        local changes, default = false, true
        for name, value in pairs(new) do
            changes = changes or value ~= shape[name]
            default = default and value == SHAPE[name]
        end
        if changes then
            setShape(new.round, new.pad, new.x, new.y)
            update()
        end

        -- форма общая для всех ников, поэтому стоит отдельно от стилей
        imgui.TextColored(MUTED, 'Форма общая для всех')
        if not default then
            local size = imgui.CalcTextSize('Сброс')
            imgui.SameLine(width - size.x)
            local p = imgui.GetCursorScreenPos()
            if imgui.InvisibleButton('reset', size) then
                setShape(SHAPE.round, SHAPE.pad, SHAPE.x, SHAPE.y)
                update()
            end
            textAt(list, p.x, p.y, imgui.IsItemHovered() and TEXT or ACCENT, 'Сброс')
        end
    end

    local function drawPresets(width, nick)
        local gap, height = 8 * S, 28 * S
        local step = math.floor((width - gap * 3) / 4)
        local current = styleText(nick.style):gsub('%d+', '', 1) -- скорость не сравниваем

        for i, preset in ipairs(presets) do
            if i % 4 ~= 1 then imgui.SameLine(0, gap) end
            local list, p = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
            if imgui.InvisibleButton('preset' .. i, Vec2(step, height)) then
                nick.style = presetStyle(i)
                reload()
                update()
            end
            local chosen = styleText(preset.style):gsub('%d+', '', 1) == current
            if chosen or imgui.IsItemHovered() then
                list:AddRect(Vec2(p.x - 3, p.y - 3), Vec2(p.x + step + 3, p.y + height + 3), color(chosen and TEXT or MUTED), 8 * S, 15, 2)
            end
            plate(list, samples[i - 1], p.x, p.y, p.x + step, p.y + height, 6 * S)
            local size = imgui.CalcTextSize(preset.name)
            letters(list, imgui.GetFont(), p.x + (step - size.x) / 2, p.y + (height - size.y) / 2, preset.name, preset.style)
        end
    end

    local function drawColors(nick)
        local colors = nick.style.colors
        local flags = imgui.ColorEditFlags
        for i = 1, #colors do
            if i > 1 then imgui.SameLine(0, 6 * S) end
            if imgui.ColorButton('color' .. i, rgb(colors[i]), flags.NoTooltip, Vec2(28 * S, 28 * S)) then
                imgui.OpenPopup('picker' .. i)
            end
            if imgui.BeginPopup('picker' .. i) then
                local value = edit[i - 1]
                imgui.PushItemWidth(190 * S)
                if imgui.ColorPicker3('##picker', value, flags.NoSidePreview + flags.NoSmallPreview + flags.DisplayHex) then
                    colors[i] = ('%02X%02X%02X'):format(value[0] * 255 + 0.5, value[1] * 255 + 0.5, value[2] * 255 + 0.5)
                    update()
                end
                imgui.PopItemWidth()
                imgui.EndPopup()
            end
        end
        if #colors < MAX_COLORS then
            imgui.SameLine(0, 6 * S)
            if button('+', 28 * S) then
                table.insert(colors, 'FFFFFF')
                reload()
                update()
            end
        end
        if #colors > 1 then
            imgui.SameLine(0, 6 * S)
            if button('-', 28 * S) then
                table.remove(colors)
                update()
            end
        end
    end

    local function drawStyle(width)
        local nick = nicks[selected]
        if not nick then
            imgui.TextColored(MUTED, 'Добавь ник слева')
            return
        end

        local list, p = imgui.GetWindowDrawList(), imgui.GetCursorScreenPos()
        imgui.Dummy(Vec2(width, 48 * S))
        plate(list, native.shared.nick[selected - 1], p.x, p.y, p.x + width, p.y + 48 * S, shape.round * 2.8 * S)
        imgui.PushFont(bigFont)
        local size = imgui.CalcTextSize(nick.name)
        imgui.PopFont()
        letters(list, bigFont, p.x + (width - size.x) / 2 + shape.x * 1.6 * S, p.y + (48 * S - size.y) / 2 + shape.y * 1.6 * S, nick.name, nick.style)

        imgui.Dummy(Vec2(0, 0))
        drawPresets(width, nick)
        imgui.Dummy(Vec2(0, 0))

        local right = width - (COLUMN - 14) * S
        caption('Эффект')
        local effect = choice(EFFECTS, nick.style.effect, right)
        caption('Цвета')
        drawColors(nick)
        imgui.SetCursorPos(Vec2(COLUMN * S, imgui.GetCursorPosY() - 3 * S))
        imgui.TextColored(MUTED, EFFECTS[nick.style.effect].hint)
        caption('Скорость')
        local place, top = imgui.GetCursorScreenPos(), imgui.GetCursorPosY()
        imgui.SetCursorPosY(top + 5 * S)
        local speed = slider('speed', nick.style.speed, 0, 300, right - 56 * S)
        local text = speed == 0 and 'стоит' or speed .. '%'
        textAt(list, place.x + right - imgui.CalcTextSize(text).x, place.y + 7 * S, TEXT, text)
        imgui.SetCursorPosY(top + 36 * S)
        caption('Буквы')
        local kind = choice(LETTERS, nick.style.letters, right)

        if speed ~= nick.style.speed or effect ~= nick.style.effect or kind ~= nick.style.letters then
            nick.style.speed, nick.style.effect, nick.style.letters = speed, effect, kind
            update()
        end

        imgui.SetCursorPosX(COLUMN * S)
        imgui.PushStyleColor(imgui.Col.Text, RED)
        local removed = button('Убрать из списка', right)
        imgui.PopStyleColor()
        if removed then
            table.remove(nicks, selected)
            select(selected)
            update()
        end
    end

    imgui.OnFrame(function() return open[0] end, function()
        S = imgui.GetFontSize() / 14
        local left, right = 224 * S, 430 * S
        local screen = imgui.GetIO().DisplaySize
        imgui.SetNextWindowPos(Vec2(screen.x / 2, screen.y / 2), imgui.Cond.FirstUseEver, Vec2(0.5, 0.5))
        imgui.SetNextWindowSize(Vec2(left + right + 68 * S, 500 * S), imgui.Cond.Always)

        local flags = imgui.WindowFlags
        local fixed = flags.NoScrollbar + flags.NoScrollWithMouse
        imgui.Begin('nick_highlight', nil, flags.NoTitleBar + flags.NoResize + fixed)
        drawHeader(left + right + 40 * S)
        imgui.BeginGroup()
        drawList(left)
        drawShape(left)
        imgui.EndGroup()
        imgui.SameLine(0, 12 * S)
        imgui.BeginChild('style', Vec2(0, 0), false, flags.AlwaysUseWindowPadding + fixed)
        drawStyle(right)
        imgui.EndChild()
        imgui.End()

        -- сохраняем, когда отпустили мышь, а не на каждом шаге ползунка
        if changed and not imgui.IsAnyItemActive() then
            changed = false
            saveNicks()
        end
    end)

    -- Esc закрывает меню, а не открывает паузу
    addEventHandler('onWindowMessage', function(message, key)
        if open[0] and key == 27 and (message == 0x100 or message == 0x101) then
            consumeWindowMessage(true, false)
            if message == 0x101 then open[0] = false end
        end
    end)

    select(1)
    return open
end

------------------------------------------------------------------------- события

local menu

function sampev.onSendCommand(command)
    if command:lower():match('^%S+') ~= COMMAND:lower() then return end
    if not native then
        say('not enough memory')
    else
        local ok = true
        if not menu then
            local result
            ok, result = pcall(createMenu)
            if ok then
                menu = result
            else
                print(result)
                say('menu did not open (it needs mimgui), see moonloader.log')
            end
        end
        if ok then menu[0] = not menu[0] end
    end
    return false
end

-- Дожидаемся чата Аризоны, ставим правки и на этом всё: цикла в фоне нет.
function main()
    while not chatModule() do wait(500) end
    if not PATCH_CHAT or not native then return end

    local ok, reason = pcall(patchChat, chatModule())
    if patched then
        -- дальше ники ищет сам чат, разбирать каждое сообщение в Lua больше незачем
        sampev.onServerMessage = nil
    else
        print(ok and 'chat was updated: nicks are painted with plain colour' or reason)
    end
end

function onScriptTerminate(script, quitGame)
    if script == thisScript() and not quitGame then
        for i = #undo, 1, -1 do write(undo[i][1], undo[i][2]) end
    end
end

---------------------------------------------------- plashka_native.c, собранный код

OFFSET = {
@OFFSETS@
}
NATIVE = [[
@NATIVE@
]]

loadNicks()
loadNative()
applyNicks()
