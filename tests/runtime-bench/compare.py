#!/usr/bin/env python3
"""compare.py <before> <after>: compares two folders that CardShots or CanvasShots wrote.

Pictures (.png) are compared by their pixels, .txt files by their lines. Every difference is printed and any of them
makes it exit 1, as does a file only one folder has, or nothing to compare. recorded*.txt holds times and counts that
may differ: it is printed side by side and never fails. Python's standard library only.
"""
import difflib
import multiprocessing
import pathlib
import struct
import sys
import zlib

CHANNELS = {0: 1, 2: 3, 4: 2, 6: 4}  # gray, RGB, gray and alpha, RGBA
COLOUR = (b"iCCP", b"sRGB", b"gAMA", b"cHRM")  # these change what the same numbers look like


class Unreadable(Exception):
    pass


def read(data):
    """The header, the colour chunks and the filtered rows of a PNG."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise Unreadable("not a PNG")
    at, header, colour, packed, ended = 8, None, [], [], False
    while at + 12 <= len(data) and not ended:
        (size,), kind = struct.unpack(">I", data[at : at + 4]), data[at + 4 : at + 8]
        body = data[at + 8 : at + 8 + size]
        if len(body) != size or data[at + 8 + size : at + 12 + size] != struct.pack(">I", zlib.crc32(kind + body)):
            raise Unreadable("a damaged chunk")
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            packed.append(body)
        elif kind in COLOUR:
            colour.append((kind, body))
        ended = kind == b"IEND"
        at += 12 + size
    if header is None or not ended:
        raise Unreadable("cut short")
    width, height, depth, kind, _, _, interlaced = header
    if kind not in CHANNELS or depth not in (8, 16) or interlaced:
        raise Unreadable(f"colour type {kind}, depth {depth}, interlacing {interlaced} is not supported")
    try:
        rows = zlib.decompress(b"".join(packed))
    except zlib.error as error:
        raise Unreadable(str(error))
    if len(rows) != height * (1 + width * CHANNELS[kind] * depth // 8):
        raise Unreadable("the wrong number of bytes")
    return header, sorted(colour), rows


def pixels(header, filtered):
    """The rows with PNG's filters undone."""
    width, height, depth, kind = header[:4]
    step = CHANNELS[kind] * depth // 8
    stride = width * step
    above, out = bytes(stride), []
    for y in range(height):
        start = y * (stride + 1)
        how, row = filtered[start], bytearray(filtered[start + 1 : start + 1 + stride])
        if how == 1:
            for i in range(step, stride):
                row[i] = (row[i] + row[i - step]) & 255
        elif how == 2:
            row = bytearray((a + b) & 255 for a, b in zip(row, above))
        elif how == 3:
            for i in range(stride):
                row[i] = (row[i] + (((row[i - step] if i >= step else 0) + above[i]) >> 1)) & 255
        elif how == 4:
            for i in range(stride):
                a, b, c = (row[i - step], above[i], above[i - step]) if i >= step else (0, above[i], 0)
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - c - c)
                row[i] = (row[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        elif how != 0:
            raise Unreadable(f"row {y} has filter {how}")
        above = bytes(row)
        out.append(above)
    return out


def picture(before, after):
    """What differs between two pictures, or None. Equal bytes hold equal pixels, so few files are ever unpacked."""
    a, b = before.read_bytes(), after.read_bytes()
    try:
        (head_a, colour_a, rows_a), (head_b, colour_b, rows_b) = read(a), read(b)
        if head_a[:2] != head_b[:2]:
            return f"{head_a[0]}x{head_a[1]} became {head_b[0]}x{head_b[1]}"
        if head_a[2:4] != head_b[2:4]:
            return f"depth and colour type {head_a[2:4]} became {head_b[2:4]}"
        if colour_a != colour_b:
            return "the colour profile changed"
        if rows_a == rows_b:
            return None
        step = CHANNELS[head_a[3]] * head_a[2] // 8
        count, worst, xs, ys = 0, 0, [], []
        for y, (one, two) in enumerate(zip(pixels(head_a, rows_a), pixels(head_b, rows_b))):
            if one == two:
                continue
            for x in range(head_a[0]):
                p, q = one[x * step : (x + 1) * step], two[x * step : (x + 1) * step]
                if p != q:
                    count += 1
                    xs.append(x)
                    ys.append(y)
                    worst = max(worst, *(abs(i - j) for i, j in zip(p, q)))
    except Unreadable as error:
        return f"cannot be read: {error}"
    if not count:
        return None
    return f"{count} pixels differ, by {worst} at most, within x {min(xs)}-{max(xs)}, y {min(ys)}-{max(ys)}"


def compare(pair):
    before, after = pair
    try:
        if before.suffix == ".png":
            return before.name, picture(before, after)
        a, b = (path.read_text(encoding="utf-8", errors="surrogateescape").split("\n") for path in pair)
        lines = [line if len(line) < 400 else line[:400] + f"... ({len(line)} characters)" for line in difflib.unified_diff(a, b, "before", "after", lineterm="", n=0)]
        return before.name, "\n    ".join(["the lines differ"] + lines[2:]) if a != b else None
    except OSError as error:
        return before.name, f"cannot be read: {error}"


def main():
    if len(sys.argv) != 3 or not all(pathlib.Path(folder).is_dir() for folder in sys.argv[1:]):
        print(__doc__, file=sys.stderr)
        return 2
    before, after = (
        {path.name: path for path in pathlib.Path(folder).iterdir() if path.suffix in (".png", ".txt")} for folder in sys.argv[1:]
    )
    recorded = sorted(name for name in before.keys() | after.keys() if name.startswith("recorded"))
    names = sorted((before.keys() | after.keys()) - set(recorded))
    both = [name for name in names if name in before and name in after]
    differences = [(name, f"only in {sys.argv[1] if name in before else sys.argv[2]}") for name in names if name not in both]
    with multiprocessing.Pool() as pool:
        differences += [(name, what) for name, what in pool.imap(compare, [(before[name], after[name]) for name in both]) if what]
    for name, what in sorted(differences):
        print(f"DIFFERENT {name}: {what}")

    tables = [{}, {}]
    for name in recorded:
        for table, folder in zip(tables, (before, after)):
            for line in folder[name].read_text().splitlines() if name in folder else []:
                key, _, value = line.rpartition("\t")
                table[key] = value
    if any(tables):
        print("\nRecorded, never a failure (before, after):")
        for key in sorted(tables[0].keys() | tables[1].keys()):
            one, two = (table.get(key, "-") for table in tables)
            if key.startswith("time") or one != two:
                print(f"  {key}: {one}, {two}".replace("\t", " "))

    pictures = sum(name.endswith(".png") for name in both)
    print(f"\n{pictures} pictures and {len(both) - pictures} text files compared, {len(differences)} different")
    if not pictures:
        print("nothing to compare: no picture is in both folders")
    return 1 if differences or not pictures else 0


if __name__ == "__main__":
    sys.exit(main())
