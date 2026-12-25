"""Показывает стиль без игры: собирает тот же C-файл и рисует гифку.

    pip install pillow numpy
    python3 preview.py "flow 0.25 FF0000 FF00FF 0000FF 00FFFF 00FF00 FFFF00" rainbow.gif

Порядок: эффект, кругов в секунду, от 1 до 6 цветов. Имена эффектов берутся из enum в C.
"""
import ctypes, pathlib, re, subprocess, sys, tempfile
import numpy as np
from PIL import Image

SOURCE = pathlib.Path(__file__).resolve().parent / 'plashka_native.c'
GX, GY = map(int, re.search(r'GX = (\d+), GY = (\d+)', SOURCE.read_text(encoding='utf-8')).groups())


class Nick(ctypes.Structure):  # то же, что Nick в plashka_native.c
    _fields_ = [('name', ctypes.c_char * 28), ('on', ctypes.c_uint), ('effect', ctypes.c_uint), ('count', ctypes.c_uint),
                ('color', ctypes.c_uint * 6), ('speed', ctypes.c_float), ('text', ctypes.c_uint), ('outline', ctypes.c_uint),
                ('stamp', ctypes.c_uint), ('grid', ctypes.c_uint * (GX * GY))]


def picture(nick, width=400, height=68):
    grid = np.array(nick.grid, dtype=np.uint32).reshape(GY, GX)
    rgb = np.stack([grid >> 16 & 255, grid >> 8 & 255, grid & 255], -1).astype(np.float32)
    x, y = np.linspace(0, GX - 1, width), np.linspace(0, GY - 1, height)
    i, j = np.minimum(x.astype(int), GX - 2), np.minimum(y.astype(int), GY - 2)
    fx, fy = (x - i)[None, :, None], (y - j)[:, None, None]
    top = rgb[j][:, i] * (1 - fx) + rgb[j][:, i + 1] * fx
    low = rgb[j + 1][:, i] * (1 - fx) + rgb[j + 1][:, i + 1] * fx
    return Image.fromarray((top * (1 - fy) + low * fy).round().astype(np.uint8))


if len(sys.argv) != 3:
    raise SystemExit(__doc__)
effect, speed, *colors = sys.argv[1].split()
names = re.search(r'enum \{ (FLOW[^}]*?) \}', SOURCE.read_text(encoding='utf-8')).group(1).replace(' ', '').lower().split(',')
with tempfile.TemporaryDirectory() as folder:
    library = f'{folder}/native.so'
    subprocess.run(['gcc', '-O2', '-shared', '-fPIC', str(SOURCE), '-o', library], check=True)
    native = ctypes.CDLL(library)
nick = Nick(effect=names.index(effect), count=len(colors), speed=float(speed), stamp=0xFFFFFFFF)
for i, color in enumerate(colors[:6]):
    nick.color[i] = int(color, 16)
frames = []
for now in range(1000, 5000, 80):
    native.colors(ctypes.byref(nick), ctypes.c_uint(now))
    frames.append(picture(nick))
frames[0].save(sys.argv[2], save_all=True, append_images=frames[1:], duration=80, loop=0)
print(sys.argv[2], len(frames), 'кадров')
