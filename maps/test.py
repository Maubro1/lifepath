"""A small made-up map through the whole builder: python maps/test.py PACK. Needs osmium-tool for the last comparison."""
import os, sqlite3, subprocess, sys, tempfile
from xml.sax.saxutils import quoteattr
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build

pack = sys.argv[1]
nodes, rest = {}, []


def node(id, lat, lon, **tags): nodes[id] = (lat, lon, tags); return id


def element(kind, id, inner, tags):
    rest.append((kind, id, f'<{kind} id="{id}" version="1">{inner}' + "".join(f"<tag k={quoteattr(k)} v={quoteattr(v)}/>" for k, v in tags.items()) + f"</{kind}>"))


def way(id, refs, **tags): element("way", id, "".join(f'<nd ref="{n}"/>' for n in refs), tags)
def relation(id, members, **tags): element("relation", id, "".join(f'<member type="{t}" ref="{r}" role="{o}"/>' for t, r, o in members), {"type": "route", **tags})


# Tile 545,2680 starts at 16.35, 48.24. The region: 6 x 6 tiles and a bit; its outermost ring of tiles is cut by the edge.
LON, LAT = 16.35, 48.24
def at(x, y): return LAT + y * 0.018, LON + x * 0.03
for r in range(4):      # four streets east-west and four paths north-south, crossing in shared points
    for c in range(4): node(100 + 10 * r + c, *at(0.5 + c, 0.5 + r))
for r in range(4): way(1000 + r, [100 + 10 * r + c for c in range(4)], highway="residential", name="Lange, Straße" if r < 2 else "Ö = %")
for c in range(4): way(1010 + c, [100 + 10 * r + c for r in range(4)], highway="footway", **{0: {"name": "Lange, Straße"}, 3: {"footway": "sidewalk"}}.get(c, {}))
node(1, *at(0.2, 1.5)); node(2, *at(3.8, 2.5))
way(1020, [1, 2], railway="rail")                                            # no point in the tiles between
way(1021, [1, 100], railway="platform"); way(1022, [1, 100], highway="service", oneway="yes")
node(3, *at(1.5, 1.6), highway="bus_stop"); node(4, *at(2.5, 1.6), railway="station"); node(5, *at(2.5, 1.7), amenity="cafe")
relation(1, [("node", 1, "stop"), ("node", 2, "stop"), ("way", 1020, "")], route="train")
relation(2, [("node", 1, "stop"), ("node", 2, "stop"), ("way", 1020, ""), ("way", 999, "")], route="train")   # runs out of the source
relation(3, [("way", 1020, "")], route="hiking")
for i, (x, y) in enumerate([(0.1, 0.1), (2.05, 0.1), (2.05, 3.9), (0.1, 3.9)]): node(200 + i, *at(x, y))
way(1100, [200, 201, 202], boundary="administrative"); way(1101, [202, 203, 200], boundary="administrative")
relation(10, [("way", 1100, "outer"), ("way", 1101, "outer")], type="boundary", boundary="administrative", admin_level="8", name="West")
relation(11, [("way", 1100, "outer")], type="boundary", boundary="administrative", admin_level="4", name="Land")
way(1102, [200, 201, 100, 200], place="suburb", name="Eck")
for i, (x, y) in enumerate([(2.1, 0.1), (9, 0.1), (9, 3.9), (2.1, 3.9)]): node(210 + i, *at(x, y))
way(1103, [210, 211, 212, 213, 210]); relation(12, [("way", 1103, "outer")], type="boundary", boundary="administrative", admin_level="8", name="Over the edge")

with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
    with open(f"{d}/raw.osm", "w", encoding="utf-8") as f:
        f.write('<osm version="0.6">' + "".join(f'<node id="{i}" version="1" lat="{a:.7f}" lon="{o:.7f}">' + "".join(f"<tag k={quoteattr(k)} v={quoteattr(v)}/>" for k, v in t.items()) + "</node>"
                for i, (a, o, t) in sorted(nodes.items())) + "".join(x for _, _, x in sorted(rest, key=lambda e: (e[0] != "way", e[1]))) + "</osm>")
    corners = [at(-0.5, -0.5), at(4.5, -0.5), at(4.5, 4.5), at(-0.5, 4.5)]
    with open(f"{d}/r.poly", "w") as f: f.write("none\n1\n" + "".join(f"   {o:.6E}   {a:.6E}\n" for a, o in corners) + "END\nEND\n")
    out = f"{d}/{build.REGION}-2026-01-01.sqlite"
    build.build(pack, f"{d}/raw.osm", f"{d}/r.poly", "2026-01-01", out)
    db = sqlite3.connect(out)
    rows = lambda sql: db.execute(sql).fetchall()
    assert rows("SELECT count(*), sum(partial) FROM tile") == [(36, 20)], rows("SELECT count(*), sum(partial) FROM tile")
    assert rows("SELECT id FROM route") == [(1,)]
    # The straight line from (0.2, 1.5) to (3.8, 2.5) passes 0.2...2 in row 1 and 2...3.8 in row 2.
    x, y = 545, 2680
    crossed = {(x, y + 1), (x + 1, y + 1), (x + 2, y + 2), (x + 3, y + 2)}
    assert crossed <= set(rows("SELECT x, y FROM routeTile")) <= crossed | {(x + 1, y + 2), (x + 2, y + 1)}, rows("SELECT x, y FROM routeTile")
    # Streets in West: two rows and a path of one name joined, the two other rows (one name, no shared point), one path without a name.
    assert rows("SELECT id, level, name, streets FROM area ORDER BY id") == [(-1102, 12, "Eck", 0), (10, 8, "West", 4), (12, 8, "Over the edge", None)], rows("SELECT id, level, name, streets FROM area ORDER BY id")
    build.index(out, f"{d}/index.json"); print(open(f"{d}/index.json").read())
    db.close()
    build.check(pack, out, f"{d}/raw.osm", small=True)
    db = sqlite3.connect(out); db.execute("UPDATE tile SET data = x'4b04' WHERE x = 546 AND y = 2681"); db.commit(); db.close()
    try: build.check(pack, out, f"{d}/raw.osm", small=True)
    except (subprocess.CalledProcessError, build.zlib.error): print("a damaged block is noticed")
    else: raise SystemExit("a damaged block went unnoticed")
