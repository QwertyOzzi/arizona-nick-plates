"""Собирает plashka_native.c и вставляет байты в nick_highlight.template.lua.

Нужны python3, gcc и binutils под Linux. На Windows проще всего через WSL:
    sudo apt install gcc python3
    python3 build.py
Результат: zz_nick_highlight.lua, его и кладём в moonloader.
"""
import pathlib, re, subprocess, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SOURCE, TEMPLATE, RESULT = HERE / 'plashka_native.c', HERE / 'nick_highlight.template.lua', HERE / 'zz_nick_highlight.lua'

FLAGS = '''-m32 -march=pentium4 -mfpmath=sse -Os -fPIC -ffreestanding -fno-builtin -fno-stack-protector
    -fno-asynchronous-unwind-tables -fno-unwind-tables -fvisibility=hidden -mstackrealign -fno-tree-vectorize
    -fno-tree-slp-vectorize -fcf-protection=none -fno-ident -fomit-frame-pointer
    -Wall -Wextra -Wno-unused-parameter'''.split()

# Код, за ним константы, в конце общая с Lua область shared. Выравнивание 16 нужно SSE.
LAYOUT = '''SECTIONS {
    . = 0;
    .blob : { *(.text .text.*) . = ALIGN(16); *(.rodata .rodata.*) *(.got .got.*) *(.data .data.*) . = ALIGN(64); shared = .; }
    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}'''

NAMES = ('stub_rect stub_label stub_find stub_measure link_rect link_text link_found link_split link_none '
         'link_measure colors fill shared vertices indices').split()


def run(*command):
    return subprocess.run([str(c) for c in command], check=True, stdout=subprocess.PIPE, text=True).stdout


with tempfile.TemporaryDirectory() as folder:
    folder = pathlib.Path(folder)
    (folder / 'flat.ld').write_text(LAYOUT)
    run('gcc', *FLAGS, '-c', SOURCE, '-o', folder / 'native.o')
    run('ld', '-m', 'elf_i386', '-T', folder / 'flat.ld', '-o', folder / 'native.elf', folder / 'native.o')
    if 'no relocations' not in run('env', 'LC_ALL=C', 'readelf', '-r', folder / 'native.elf'):
        raise SystemExit('в коде остались внешние ссылки, в памяти игры он не заработает')
    run('objcopy', '-O', 'binary', '-j', '.blob', folder / 'native.elf', folder / 'native.bin')
    symbols = {line.split()[2]: int(line.split()[0], 16) for line in run('nm', folder / 'native.elf').splitlines()
               if len(line.split()) == 3}
    code = (folder / 'native.bin').read_bytes()[:symbols['shared']]

text = SOURCE.read_text(encoding='utf-8')
gx, gy = map(int, re.search(r'GX = (\d+), GY = (\d+)', text).groups())
side = int(re.search(r'SIDE = (\d+)', text).group(1))
columns, rows = gx + side * 2, gy + 2
symbols['vertices'], symbols['indices'] = columns * rows, (columns - 1) * (rows - 1) * 6

offsets = '\n'.join('    ' + ', '.join(f'{name} = {symbols[name]}' for name in NAMES[i:i + 4]) + ','
                    for i in range(0, len(NAMES), 4))
digits = code.hex().upper()
native = '\n'.join(digits[i:i + 110] for i in range(0, len(digits), 110))

script = TEMPLATE.read_text(encoding='utf-8').replace('@OFFSETS@', offsets).replace('@NATIVE@', native)
RESULT.write_bytes(script.encode('utf-8'))
print(f'{RESULT.name}: {len(code)} байт кода, {columns * rows} вершин на плашку')
