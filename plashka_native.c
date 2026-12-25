/* Copyright (c) 2026 Zagomez (QwertyOzzi). Лицензия MIT: https://github.com/QwertyOzzi/arizona-nick-plates */

/*
 * Нативная часть zz_nick_highlight.lua: поиск ников в строке чата и рисование плашек.
 * Работает внутри _chat.asi, поэтому Lua не нужна ни на каждое сообщение, ни на каждый кадр.
 * В папку игры этот файл класть не надо: собранные байты уже лежат в конце скрипта.
 *
 * Сборка в плоский кусок кода без внешних ссылок:
 *   gcc -m32 -march=pentium4 -mfpmath=sse -Os -fPIC -ffreestanding -fno-builtin -fno-stack-protector
 *       -fno-asynchronous-unwind-tables -fvisibility=hidden -mstackrealign -fcf-protection=none -c
 *   ld -m elf_i386, секции .text и .rodata подряд, в конце с шагом 64 байта символ shared
 *   objcopy -O binary
 */
typedef unsigned char  u8;
typedef unsigned short u16;
typedef unsigned int   u32;

enum { GX = 25, GY = 4, MAX_NICKS = 64, MAX_COLORS = 6 };          /* сетка цветов плашки 25 на 4 */
enum { SIDE = 6, COLUMNS = GX + SIDE * 2, ROWS = GY + 2,           /* плюс точки на скругления и края */
       VERTICES = COLUMNS * ROWS, INDICES = (COLUMNS - 1) * (ROWS - 1) * 6 };
enum { FLOW, AURORA, HEAT, BEAM };              /* перелив, свечение, волны, блик */
#define DIRTY 0xFFFFFFFFu

typedef struct { u32 effect, count, color[MAX_COLORS]; float speed; u32 text, outline; } Style;
typedef struct { char name[28]; u32 on; Style style; u32 stamp, grid[GY * GX]; } Nick;
typedef struct { float x, y, u, v; u32 color; } Vertex;

#ifdef __i386__
#define THISCALL __attribute__((thiscall))
#define STDCALL  __attribute__((stdcall))
#else
#define THISCALL
#define STDCALL
#endif

/* Адреса функций чата и список ников заполняет Lua. */
typedef struct {
    void (THISCALL *text)(void *list, void *font, float size, const float *pos, u32 color,
                          const char *begin, const char *end, float wrap, const float *clip, int tags, int outline);
    void (THISCALL *reserve)(void *list, int indices, int vertices);
    u32  (STDCALL *tick)(void);
    float round, pad, x, y;          /* скругление, лишняя ширина с каждого бока, сдвиг ника вправо и вниз */
    u32  count;
    Nick nick[MAX_NICKS];
} Shared;

/* ------------------------------------------------------------- эффекты */

typedef struct { float r, g, b; } Color;

static Color unpack(u32 c)
{
    Color o = { (c >> 16) & 255, (c >> 8) & 255, c & 255 };
    return o;
}

static u32 pack(Color c)
{
    u32 r = c.r > 255 ? 255 : (u32)(c.r + 0.5f), g = c.g > 255 ? 255 : (u32)(c.g + 0.5f), b = c.b > 255 ? 255 : (u32)(c.b + 0.5f);
    return 0xFF000000u | r << 16 | g << 8 | b;
}

static Color mix(Color a, Color b, float t)
{
    Color o = { a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t };
    return o;
}

/* Свет поверх цвета: чем ярче, тем ближе к белому, но не выше. */
static Color light(Color a, Color b, float t)
{
    Color o = { a.r + b.r * t * (1 - a.r / 255), a.g + b.g * t * (1 - a.g / 255), a.b + b.b * t * (1 - a.b / 255) };
    return o;
}

static float absolute(float x) { return x < 0 ? -x : x; }

static float fraction(float x)
{
    x -= (float)(int)x;
    return x < 0 ? x + 1 : x;
}

/* sin(2*pi*x) с точностью около 0.1% */
static float wave(float x)
{
    x = fraction(x) * 2 - 1;
    x = 4 * x * (absolute(x) - 1);
    return x * (0.775f + 0.225f * absolute(x));
}

/* 1 в центре, плавно до 0 на расстоянии 1 */
static float spot(float d)
{
    d = 1 - d;
    return d > 0 ? d * d * (3 - 2 * d) : 0;
}

/* Цвет на ленте из count цветов, p от 0 до 1. */
static Color ramp(const Color *c, u32 count, float p)
{
    p *= (float)(count - 1);
    u32 i = (u32)p;
    if (i + 1 >= count) return c[count - 1];
    return mix(c[i], c[i + 1], p - (float)i);
}

/* Пересчитывает сетку цветов плашки. Одна сетка на ник, а не на каждую плашку в чате. */
void colors(Nick *n, u32 now)
{
    const Style *s = &n->style;
    if (n->stamp == now || (s->speed == 0 && n->stamp != DIRTY)) return;
    n->stamp = now;

    u32 count = s->count < 1 ? 1 : s->count > MAX_COLORS ? MAX_COLORS : s->count;
    float t = (float)(now % 3600000u) * 0.001f * s->speed;
    Color c[MAX_COLORS];
    float cx[MAX_COLORS], cy[MAX_COLORS];
    for (u32 i = 0; i < count; i++) {
        float k = (float)i;
        c[i] = unpack(s->color[i]);
        cx[i] = 0.5f + 0.52f * wave(t * (0.6f + 0.23f * k) + 0.37f * k);
        cy[i] = 0.5f + 0.60f * wave(t * (0.4f + 0.31f * k) + 0.61f * k);
    }

    for (u32 y = 0; y < GY; y++) {
        float v = (float)y / (GY - 1);
        for (u32 x = 0; x < GX; x++) {
            float u = (float)x / (GX - 1);
            Color o;
            if (s->effect == AURORA) {
                o = c[0];
                for (u32 i = 1; i < count; i++) {
                    float dx = (u - cx[i]) * 2.4f, dy = (v - cy[i]) * 0.9f;
                    o = light(o, c[i], spot(dx * dx + dy * dy));
                }
            } else if (s->effect == HEAT) {
                float h = 0.5f + 0.32f * wave(u * 0.8f - t) + 0.20f * wave(u * 1.9f + t * 0.7f + 0.3f)
                        + 0.24f * (0.5f - v) * wave(u * 0.7f + t * 0.4f);
                o = ramp(c, count, h < 0 ? 0 : h > 1 ? 1 : h);
            } else if (s->effect == BEAM) {
                float d = u - (fraction(t) * 2.0f - 0.5f) + (v - 0.5f) * 0.12f;
                o = count > 1 ? mix(c[0], c[1], 0.5f + 0.5f * wave(u * 0.5f - t * 0.5f)) : c[0];
                if (count > 3) o = light(o, c[3], spot(absolute(d) * 2.2f) * 0.8f);
                if (count > 2) o = light(o, c[2], spot(absolute(d) * 7.0f));
            } else if (s->speed == 0) {
                o = ramp(c, count, u);
            } else {
                float p = fraction(u * (count > 2 ? 1.0f : 0.5f) - t) * (float)count;
                u32 i = (u32)p;
                if (i >= count) i = 0;
                o = mix(c[i], c[i + 1 < count ? i + 1 : 0], p - (float)(u32)p);
            }
            n->grid[y * GX + x] = pack(o);
        }
    }
}

/* a и b смешиваются в долях part / 256 */
static u32 blend(u32 a, u32 b, u32 part)
{
    u32 rest = 256 - part;
    return (((a & 0xFF00FF) * rest + (b & 0xFF00FF) * part) >> 8 & 0xFF00FF)
         | (((a >> 8 & 255) * rest + (b >> 8 & 255) * part) & 0xFF00);
}

/* Рисует плашку треугольниками: цвета из сетки, углы скруглены, снаружи край обведён прозрачными
   точками, это его сглаживает. swap = 1 для ImGui из mimgui: там красный и синий стоят наоборот. */
void fill(const Nick *n, Vertex *out, u16 *index, u32 first, const float *uv,
          float x0, float y0, float x1, float y1, float round, u32 swap)
{
    /* четверть окружности шагами по 18 градусов: отступ от бокового края и от верхнего, в долях радиуса */
    static const float bend[SIDE + 1][2] = {
        { 0, 1 }, { 0, 1 }, { 0.049f, 0.691f }, { 0.191f, 0.412f }, { 0.412f, 0.191f }, { 0.691f, 0.049f }, { 1, 0 }
    };
    struct { float x, cut; u32 cell, part; } point[COLUMNS][2];     /* [1]: та же точка, вынесенная за край */
    float limit = (x1 - x0 < y1 - y0 ? x1 - x0 : y1 - y0) * 0.5f;

    x0 += 0.5f; y0 += 0.5f; x1 -= 0.5f; y1 -= 0.5f;
    round = (round < limit ? round : limit) - 0.5f;
    if (round < 0) round = 0;

    for (u32 column = 0; column < COLUMNS; column++) {
        u32 right = column >= SIDE + GX;
        u32 near = right ? COLUMNS - 1 - column : column < SIDE ? column : SIDE;
        for (u32 outside = 0; outside < 2; outside++) {
            float in = bend[near][0] * round - (outside ? 1 - bend[near][0] : 0);
            float x = right ? x1 - in : near < SIDE ? x0 + in
                    : x0 + round + (x1 - x0 - round * 2) * (float)(column - SIDE) / (GX - 1);
            float p = (x - x0) / (x1 - x0) * (GX - 1);
            u32 cell;
            p = p < 0 ? 0 : p > GX - 1 ? GX - 1 : p;
            cell = p < GX - 2 ? (u32)p : GX - 2;
            point[column][outside].x = x;
            point[column][outside].cut = bend[near][1] * round - (outside ? 1 - bend[near][1] : 0);
            point[column][outside].cell = cell;
            point[column][outside].part = (u32)((p - (float)cell) * 256);
        }
    }

    for (u32 row = 0; row < ROWS; row++) {
        u32 y = row == 0 ? 0 : row > GY ? GY - 1 : row - 1;
        for (u32 column = 0; column < COLUMNS; column++, out++) {
            u32 outside = row == 0 || row == ROWS - 1 || column == 0 || column == COLUMNS - 1;
            float cut = point[column][outside].cut;
            const u32 *grid = &n->grid[y * GX + point[column][outside].cell];
            u32 c = blend(grid[0], grid[1], point[column][outside].part);

            if (swap) c = (c & 0xFF00) | c >> 16 | (c & 255) << 16;
            out->x = point[column][outside].x;
            out->y = y0 + cut + (y1 - y0 - cut * 2) * (float)y / (GY - 1);
            out->u = uv[0];
            out->v = uv[1];
            out->color = c | (outside ? 0 : 0xFF000000u);

            if (row < ROWS - 1 && column < COLUMNS - 1) {
                u32 a = first + row * COLUMNS + column, b = a + COLUMNS;
                *index++ = a; *index++ = a + 1; *index++ = b + 1;
                *index++ = a; *index++ = b + 1; *index++ = b;
            }
        }
    }
}

/* ------------------------------------------------------- вставки в чат */
#ifdef __i386__

extern Shared shared __attribute__((visibility("hidden")));
#define AT(type, base, offset) (*(type *)((u8 *)(base) + (offset)))

static int word(u8 c)
{
    return c == '_' || (u8)(c - '0') < 10 || (u8)((c | 32) - 'a') < 26;
}

static Nick *lookup(const char *text, u32 length)
{
    for (u32 i = 0; i < shared.count; i++) {
        Nick *n = &shared.nick[i];
        u32 k = 0;
        while (k < length && n->name[k] == text[k]) k++;
        if (n->on && k == length && !n->name[k]) return n;
    }
    return 0;
}

/* Ищет в строке ник из списка. 0 - ничего, 1 - встретилась '@' (дальше ищет сам чат), 2 - ник. */
__attribute__((used)) int find(const char *text, u32 pos, u32 size, u32 *out)
{
    for (; pos < size; pos++) {
        u8 c = text[pos];
        if (c == '@') { out[0] = pos; return 1; }
        if (pos && word(c) && word(text[pos - 1])) continue;
        for (u32 i = 0; i < shared.count; i++) {
            const char *name = shared.nick[i].name;
            u32 k = 0;
            if (!shared.nick[i].on) continue;
            while (name[k] && name[k] == text[pos + k]) k++;
            if (!name[k] && k && !(word(name[k - 1]) && word(text[pos + k]))) {
                out[0] = pos;
                out[1] = k;
                return 2;
            }
        }
    }
    return 0;
}

/* mention: класс чата, строка std::string лежит со смещения 4. */
static const char *name(const void *mention)
{
    return AT(u32, mention, 0x18) > 15 ? AT(const char *, mention, 4) : (const char *)mention + 4;
}

/* На сколько плашка из списка шире родной. Чат спрашивает ширину, когда меряет строку. */
__attribute__((used)) float grow(const void *mention)
{
    return lookup(name(mention), AT(u32, mention, 0x14)) ? shared.pad * 2 : 0;
}

/* '@' в начале - настоящее упоминание, его чат рисует сам. */
__attribute__((used)) int draw(void *list, u32 *args, void *mention)
{
    const char *text = name(mention);
    if (*text == '@') return 0;
    Nick *n = lookup(text, AT(u32, mention, 0x14));
    if (!n) return 1;                           /* ник убрали из списка: плашки нет, текст останется */
    colors(n, shared.tick());

    /* args: левый верхний угол, правый нижний, цвет, скругление, флаги. Правый край сдвигаем прямо
       в памяти чата: по нему он отсчитывает, где продолжать строку. */
    float *min = (float *)args[0], *max = (float *)args[1];
    max[0] += shared.pad * 2;
    shared.reserve(list, INDICES, VERTICES);
    fill(n, AT(Vertex *, list, 0x34), AT(u16 *, list, 0x38), AT(u32, list, 0x28), AT(const float *, list, 0x2C),
         min[0], min[1], max[0], max[1], shared.round, 0);
    AT(u32, list, 0x34) += VERTICES * sizeof(Vertex);
    AT(u32, list, 0x38) += INDICES * sizeof(u16);
    AT(u32, list, 0x28) += VERTICES;
    return 1;
}

/* args: font, size, pos, color, begin, end, wrap, clip, tags, outline; fonts[3] - контурный шрифт плашки */
__attribute__((used)) void label(void *list, u32 *args, void **fonts)
{
    const char *begin = (const char *)args[4], *end = (const char *)args[5];
    if (*begin == '@') return;
    Nick *n = lookup(begin, (u32)(end - begin));
    if (n) {
        float *pos = (float *)args[2];
        pos[0] += shared.pad + shared.x;
        pos[1] += shared.y;
    }
    if (!n || n->style.outline)
        shared.text(list, fonts[3], *(float *)&args[1], (const float *)args[2], 0xFF000000u, begin, end,
                    *(float *)&args[6], (const float *)args[7], 0, 1);
    args[3] = n ? n->style.text : 0xFFFFFFFFu;
}

/* Переходники между кодом чата и функциями выше. link_*: сюда Lua впишет адреса в чате. */
__asm__(".intel_syntax noprefix\n"
".globl stub_rect, stub_label, stub_find, stub_measure\n"
".globl link_rect, link_text, link_found, link_split, link_none, link_measure\n"
"stub_rect:\n"                      /* ecx = list, esi = mention, на стеке min max color rounding flags */
"    lea  eax, [esp + 4]\n"
"    push ecx\n"
"    push esi\n"
"    push eax\n"
"    push ecx\n"
"    call draw\n"
"    add  esp, 12\n"
"    pop  ecx\n"
"    test eax, eax\n"
"    jz   1f\n"
"    ret  0x14\n"
"1:  .byte 0xE9\n"
"link_rect: .long 0\n"
"stub_label:\n"                     /* ecx = list, eax = массив шрифтов, на стеке 10 аргументов */
"    lea  edx, [esp + 4]\n"
"    push ecx\n"
"    push eax\n"
"    push edx\n"
"    push ecx\n"
"    call label\n"
"    add  esp, 12\n"
"    pop  ecx\n"
"    .byte 0xE9\n"
"link_text: .long 0\n"
"stub_find:\n"                      /* eax = текст, ecx = откуда искать, edx = длина, edi = std::string */
"    sub  esp, 8\n"
"    mov  esi, esp\n"
"    push esi\n"
"    push edx\n"
"    push ecx\n"
"    push eax\n"
"    call find\n"
"    add  esp, 16\n"
"    pop  ecx\n"
"    pop  edx\n"
"    cmp  eax, 1\n"
"    jb   3f\n"
"    ja   2f\n"
"    mov  eax, [ebp - 0x60]\n"      /* '@': eax = где нашли, esi = конец строки */
"    mov  esi, [edi + 0x10]\n"
"    add  esi, eax\n"
"    add  eax, ecx\n"
"    .byte 0xE9\n"
"link_found: .long 0\n"
"2:  mov  [ebp - 0x6C], ecx\n"      /* ник: место и длина */
"    mov  [ebp - 0x60], edx\n"
"    .byte 0xE9\n"
"link_split: .long 0\n"
"3:  .byte 0xE9\n"
"link_none: .long 0\n"
"stub_measure:\n"                   /* ecx = mention, ширина возвращается в st(0) */
"    push ecx\n"
"    call 4f\n"
"    pop  ecx\n"
"    push ecx\n"
"    call grow\n"
"    pop  ecx\n"
"    faddp\n"
"    ret\n"
"4:  push ebp\n"                    /* первые 6 байт родной функции, дальше она сама */
"    mov  ebp, esp\n"
"    sub  esp, 8\n"
"    .byte 0xE9\n"
"link_measure: .long 0\n"
".att_syntax\n");
#endif
