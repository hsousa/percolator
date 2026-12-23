#!/usr/bin/python3
"""Generate ProgramIconData.swift from scripts/program-icons.json and a Simple Icons package (#1393).

Usage: python3 -I scripts/gen-program-icons.py <unpacked simple-icons package folder>
Fetch the package first, the version program-icons.json names:
  curl -fsSL -o <dir>/simple-icons.tgz https://registry.npmjs.org/simple-icons/-/simple-icons-<version>.tgz
An entry maps program names to an `icon` (a Simple Icons slug) or a `symbol` (an SF Symbol). Paths become absolute
M/L/C/Z commands (24 x 24 box, two decimals), so the app needs no SVG parser. Output is deterministic. Prints the logos
with a licence of their own: they belong in THIRD_PARTY_NOTICES.md. A licence outside ALLOWED is refused.
"""
import json
import math
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "packages", "PercolatorUI", "Sources", "PercolatorUI", "ProgramIcons", "ProgramIconData.swift")
ALLOWED = {"CC0-1.0", "MIT", "BSD-3-Clause", "Apache-2.0", "CC-BY-3.0", "CC-BY-4.0", "CC-BY-SA-2.5", "CC-BY-SA-3.0",
           "CC-BY-SA-4.0"}
ARITY = {"M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Q": 4, "T": 2, "A": 7, "Z": 0}
NUMBER = re.compile(r"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?")


def commands(data):
    """(letter, numbers) per command, implicit repeats expanded. Arc flags may be packed (`a1 1 0 011 1`)."""
    at, letter = 0, None
    while True:
        while at < len(data) and data[at] in " ,\t\r\n":
            at += 1
        if at == len(data):
            return
        if data[at].isalpha():
            letter = data[at]
            at += 1
            if letter.upper() == "Z":
                yield letter, []
                continue
        elif letter is None or letter.upper() == "Z":
            raise ValueError(f"number without a command at {at}")
        numbers = []
        for index in range(ARITY[letter.upper()]):
            while data[at] in " ,\t\r\n":
                at += 1
            if letter.upper() == "A" and index in (3, 4):
                if data[at] not in "01":
                    raise ValueError(f"bad arc flag at {at}")
                numbers.append(float(data[at]))
                at += 1
                continue
            match = NUMBER.match(data, at)
            if not match:
                raise ValueError(f"bad number at {at}")
            numbers.append(float(match.group()))
            at = match.end()
        yield letter, numbers
        letter = {"M": "L", "m": "l"}.get(letter, letter)


def arc(x0, y0, rx, ry, rotation, large, sweep, x, y):
    """An SVG arc as cubic curves (SVG 1.1 F.6)."""
    if (x0, y0) == (x, y):
        return []
    rx, ry = abs(rx), abs(ry)
    if not rx or not ry:
        return [("L", [x, y])]
    phi = math.radians(rotation)
    cos, sin = math.cos(phi), math.sin(phi)
    dx, dy = (x0 - x) / 2, (y0 - y) / 2
    px, py = cos * dx + sin * dy, -sin * dx + cos * dy
    grow = (px / rx) ** 2 + (py / ry) ** 2
    if grow > 1:
        rx, ry = rx * math.sqrt(grow), ry * math.sqrt(grow)
    bottom = (rx * py) ** 2 + (ry * px) ** 2
    factor = math.sqrt(max(0, (rx * ry) ** 2 - bottom) / bottom) * (-1 if large == sweep else 1)
    cxp, cyp = factor * rx * py / ry, -factor * ry * px / rx
    cx, cy = cos * cxp - sin * cyp + (x0 + x) / 2, sin * cxp + cos * cyp + (y0 + y) / 2
    start = math.atan2((py - cyp) / ry, (px - cxp) / rx)
    delta = math.atan2((-py - cyp) / ry, (-px - cxp) / rx) - start
    if sweep and delta < 0:
        delta += 2 * math.pi
    elif not sweep and delta > 0:
        delta -= 2 * math.pi
    count = max(1, math.ceil(abs(delta) / (math.pi / 2) - 1e-9))
    step = delta / count
    k = 4 / 3 * math.tan(step / 4)

    def at(u, v):
        return [cos * rx * u - sin * ry * v + cx, sin * rx * u + cos * ry * v + cy]

    out = []
    for index in range(count):
        a, b = start + index * step, start + (index + 1) * step
        out.append(("C", at(math.cos(a) - k * math.sin(a), math.sin(a) + k * math.cos(a))
                    + at(math.cos(b) + k * math.sin(b), math.sin(b) - k * math.cos(b))
                    + at(math.cos(b), math.sin(b))))
    out[-1][1][4:] = [x, y]
    return out


def absolute(data):
    out = []
    x = y = sx = sy = 0.0
    control, previous = None, ""
    for letter, n in commands(data):
        kind = letter.upper()
        if letter.islower():
            if kind == "H":
                n = [n[0] + x]
            elif kind == "V":
                n = [n[0] + y]
            elif kind == "A":
                n = n[:5] + [n[5] + x, n[6] + y]
            else:
                n = [value + (y if index % 2 else x) for index, value in enumerate(n)]
        mirrored = [2 * x - control[0], 2 * y - control[1]] if control else [x, y]
        if kind == "Z":
            out.append(("Z", []))
            x, y, control, previous = sx, sy, None, kind
            continue
        # A subpath may go on after Z without its own M.
        if previous == "Z" and kind != "M":
            out.append(("M", [x, y]))
        control_next = None
        if kind == "M":
            sx, sy = n
            out.append(("M", n))
        elif kind in "LHV":
            n = [n[0], y] if kind == "H" else [x, n[0]] if kind == "V" else n
            out.append(("L", n))
        elif kind in "CS":
            if kind == "S":
                n = (mirrored if previous in ("C", "S") else [x, y]) + n
            control_next = n[2:4]
            out.append(("C", n))
        elif kind in "QT":
            if kind == "T":
                n = (mirrored if previous in ("Q", "T") else [x, y]) + n
            q = control_next = n[:2]
            end = n[2:]
            out.append(("C", [x + 2 / 3 * (q[0] - x), y + 2 / 3 * (q[1] - y),
                              end[0] + 2 / 3 * (q[0] - end[0]), end[1] + 2 / 3 * (q[1] - end[1])] + end))
            n = end
        elif kind == "A":
            out.extend(arc(x, y, *n))
        x, y = n[-2:]
        control, previous = control_next, kind
    return " ".join(" ".join([kind] + [number(value) for value in values]) for kind, values in out)


def number(value):
    text = f"{value:.2f}".rstrip("0").rstrip(".")
    return "0" if text in ("-0", "") else text


def main(argv):
    if len(argv) != 2:
        sys.exit(__doc__)
    package = argv[1]
    with open(os.path.join(HERE, "program-icons.json"), encoding="utf-8") as f:
        config = json.load(f)
    with open(os.path.join(package, "package.json"), encoding="utf-8") as f:
        version = json.load(f)["version"]
    if version != config["simpleIconsVersion"]:
        sys.exit(f"program-icons.json wants Simple Icons {config['simpleIconsVersion']}, the folder has {version}")
    with open(os.path.join(package, "data", "simple-icons.json"), encoding="utf-8") as f:
        metadata = {icon["slug"]: icon for icon in json.load(f)}
    seen, lines, own = set(), [], []
    for entry in config["icons"]:
        for program in entry["programs"]:
            if program in seen or re.search(r"[\s|\\\"]", program):
                sys.exit(f"duplicate or malformed program name {program!r}")
            seen.add(program)
        programs = " ".join(entry["programs"])
        if "symbol" in entry:
            lines.append(f"{programs}|symbol|{entry['symbol']}")
            continue
        slug = entry["icon"]
        icon = metadata.get(slug) or sys.exit(f"no Simple Icons logo {slug!r}")
        licence = icon.get("license", {}).get("type", "CC0-1.0")
        if licence not in ALLOWED:
            sys.exit(f"{slug}: licence {licence} can't be bundled; use a symbol")
        if licence != "CC0-1.0":
            own.append(f"{icon['title']} ({licence}, {icon['source']})")
        with open(os.path.join(package, "icons", slug + ".svg"), encoding="utf-8") as f:
            svg = f.read()
        paths = re.findall(r'<path d="([^"]+)"/>', svg)
        if len(paths) != 1 or 'viewBox="0 0 24 24"' not in svg:
            sys.exit(f"{slug}: unexpected SVG shape")
        lines.append(f"{programs}|{icon['hex']}|{absolute(paths[0])}")
    out = [
        "// GENERATED by scripts/gen-program-icons.py from scripts/program-icons.json. DO NOT EDIT.",
        f"// Logos: Simple Icons {version} (CC0-1.0; the exceptions are in THIRD_PARTY_NOTICES.md).",
        "",
        "// swiftlint:disable line_length",
        "// Generated data: a logo is one line.",
        "",
        "enum ProgramIconData {",
        "    /// One icon per line: `<program> <program>|<brand colour>|<path>` or `<program>|symbol|<SF Symbol>`. Paths are",
        "    /// absolute M/L/C/Z commands in a 24 x 24 box.",
        '    static let table = """',
    ]
    out.extend("    " + line for line in lines)
    out += ['    """', "}", "// swiftlint:enable line_length"]
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="ascii") as f:
        f.write("\n".join(out) + "\n")
    print("\n".join(own))


if __name__ == "__main__":
    main(sys.argv)
