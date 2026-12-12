"""Dominant colours + a coarse brightness map of a PNG, to tell a splash screen from real UI.

Usage: python3 png_summary.py <file.png>
"""
import sys
import zlib
import struct
from collections import Counter


def pixels(path):
    data = open(path, 'rb').read()
    pos = 8
    idat = b''
    w = h = 0
    ct = 0
    while pos < len(data):
        ln = struct.unpack('>I', data[pos:pos + 4])[0]
        typ = data[pos + 4:pos + 8]
        ch = data[pos + 8:pos + 8 + ln]
        if typ == b'IHDR':
            w, h, bd, ct = struct.unpack('>IIBB', ch[:10])
        elif typ == b'IDAT':
            idat += ch
        elif typ == b'IEND':
            break
        pos += 12 + ln
    raw = zlib.decompress(idat)
    bpp = 4 if ct == 6 else 3
    stride = w * bpp
    prev = bytearray(stride)
    p = 0
    for y in range(h):
        f = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
        if f == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xff
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xff
        elif f == 3:
            for i in range(stride):
                line[i] = (line[i] + ((line[i - bpp] if i >= bpp else 0) + prev[i]) // 2) & 0xff
        elif f == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 0xff
        yield w, h, bpp, line
        prev = line


def main(path):
    w = h = 0
    colours = Counter()
    for w, h, bpp, line in pixels(path):
        for x in range(0, w, 8):
            colours[tuple(line[x * bpp:x * bpp + 3])] += 1
    total = sum(colours.values())
    print(f"{path}: {w}x{h}")
    for colour, count in colours.most_common(4):
        hexa = '#%02x%02x%02x' % colour
        print(f"   {hexa} {100 * count / total:5.1f}%")


if __name__ == '__main__':
    for name in sys.argv[1:]:
        main(name)
