# Trial only: how big is the detailed Dutch map in small compressed blocks?
import collections, math, sys, time, zlib
import osmium

t0 = time.time()
SKIP = {"proposed", "construction", "raceway", "abandoned", "razed", "disused", "platform", "platform_edge"}

def varint(out, n):
    n = (n << 1) ^ (n >> 63)
    while n > 127:
        out.append(n & 127 | 128); n >>= 7
    out.append(n)

def tile(lat, lon):   # web-mercator zoom 14, about 1.5 km; the app's own tiles are compared by total, not by edge
    return (int((lon + 180) / 360 * 16384), int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * 16384))

blocks, seen, names = collections.defaultdict(list), collections.Counter(), collections.Counter()
ways = points = placed = 0
stops = 0
for o in osmium.FileProcessor(sys.argv[1]).with_locations():
    if o.is_node():
        t = o.tags
        if t.get("highway") == "bus_stop" or t.get("railway") in ("tram_stop", "station", "halt") or t.get("amenity") == "ferry_terminal": stops += 1
    elif o.is_way():
        t = o.tags
        v = t.get("highway") or t.get("railway") or t.get("aerialway") or t.get("route") or t.get("man_made")
        if v is None or v in SKIP: continue
        c = [(round(n.lat * 1e6), round(n.lon * 1e6)) for n in o.nodes if n.location.valid()]
        if len(c) < 2: continue
        ways += 1; points += len(c); seen[v] += 1
        name = t.get("name") or ""
        a = tile(max(p[0] for p in c) / 1e6, min(p[1] for p in c) / 1e6); b = tile(min(p[0] for p in c) / 1e6, max(p[1] for p in c) / 1e6)
        rec = (o.id, v, name, c)
        for x in range(a[0], b[0] + 1):
            for y in range(a[1], b[1] + 1): blocks[x, y].append(rec); placed += 1

kinds = {}
def pack(recs, copies):
    recs.sort(key=lambda r: r[0])
    head, xy, txt, table, last = bytearray(), bytearray(), bytearray(), {}, 0
    la = lo = 0
    for i, v, name, c in recs:
        varint(head, i - last); last = i
        varint(head, kinds.setdefault(v, len(kinds)))
        if name not in table: table[name] = len(table); txt += name.encode() + b"\0"
        varint(head, table[name]); varint(head, len(c))
        for p, q in c:
            varint(xy, p - la); varint(xy, q - lo); la, lo = p, q
    return len(zlib.compress(bytes(head), 9)) + len(zlib.compress(bytes(xy), 9)) + len(zlib.compress(bytes(txt), 9))

sizes = [pack(r, 1) for r in blocks.values()]
sizes.sort()
print(f"streets, paths and tracks: {ways:,} with {points:,} points; stored {placed:,} times over {len(blocks):,} blocks")
print(f"blocks total {sum(sizes)/1e6:.1f} MB, median {sizes[len(sizes)//2]/1e3:.1f} kB, largest {sizes[-1]/1e3:.0f} kB")
print("kinds: " + ", ".join(f"{k} {n:,}" for k, n in seen.most_common(24)))

rel, member = collections.Counter(), set()
members = 0
for o in osmium.FileProcessor(sys.argv[2], osmium.osm.RELATION):
    t = o.tags
    if t.get("route"): k = "route " + t.get("route")
    elif t.get("boundary"): k = f"border {t.get('admin_level') or t.get('place')}"
    else: continue
    rel[k] += 1
    if t.get("route"):
        for m in o.members:
            if m.type == "w": members += 1; member.add(m.ref)
print(f"stops {stops:,}; route pieces {members:,}, different ones {len(member):,}")
print("relations: " + ", ".join(f"{k} {n:,}" for k, n in rel.most_common(24)))
print(f"measured in {time.time()-t0:.0f} s")
