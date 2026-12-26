"""Makes the map file of a whole region that LifePath can download. Run by .github/workflows/maps.yml:
  build.py filters PACK                          what osmium must keep of the source, one per line
  build.py build PACK SOURCE POLY DATE OUT       SOURCE is already filtered
  build.py check PACK DB RAW [small]             throws when anything is off; RAW is the unfiltered source; small: a made-up test map
  build.py index DB OUT                          index.json for the finished file
What is asked for, how it is read and how it is packed all come from the app's own Core code (PACK, see Sources/pack)."""
import collections, hashlib, json, os, random, re, sqlite3, subprocess, sys, tempfile, zlib

REGION, NAME = "nl", "Netherlands"
CHUNK = 4000


def selection(pack):
    """The app's three questions to the servers, as tests on tags: [(node/way/rel, [(key, pattern)])] each."""
    out = []
    for q in subprocess.run([pack, "queries"], check=True, capture_output=True, text=True).stdout.splitlines():
        found = []
        for kind, tags in re.findall(r'(node|way|rel)(?:\([^)]*\))?((?:\["[^\]]*\])+)', q):
            tests = []
            for key, op, value in re.findall(r'\["([^"]+)"(?:(=|~)"([^"]*)")?\]', tags):
                tests.append((key, {"": ".*", "=": re.escape(value), "~": value}[op]))
            if len(tests) != tags.count("["): raise SystemExit(f"cannot read {tags}")
            if (kind, tests) not in found: found.append((kind, tests))
        out.append(found)
    if [len(f) for f in out] != [6, 3, 1]: raise SystemExit(f"the app asks for something new, check build.py: {out}")
    return out


def filters(pack):
    for kind, tests in sum(selection(pack), []):
        key, value = tests[-1]   # the narrowest one; the exact test follows in `build`
        words = re.sub(r"[\^$()\\]", "", value).replace("|", ",")
        print(kind[0] + "/" + key + ("" if words == ".*" else "=" + words))


def outline(path):
    outer, holes, ring = [], [], None
    for line in open(path).read().splitlines()[1:]:
        words = line.split()
        if ring is None:
            if not words or words == ["END"]: continue
            ring = []; (holes if words[0].startswith("!") else outer).append(ring)
        elif words == ["END"]:
            if ring[0] != ring[-1]: ring.append(ring[0])
            ring = None
        else: ring.append([float(words[1]), float(words[0])])
    if not outer or ring is not None: raise SystemExit("bad outline")
    return {"outer": outer, "holes": holes}


def build(pack, source, poly, date, out):
    import osmium
    tile, area, route = selection(pack)

    def wanted(rules, kind, tags): return any(k == kind and all(key in tags and re.search(p, tags[key]) for key, p in t) for k, t in rules)
    def place(l): return {"lat": l.y / 1e7, "lon": l.x / 1e7}

    # First the routes and borders, to know which points and lines they are made of.
    relations, points, lines = [], {}, {}
    for r in osmium.FileProcessor(source, osmium.osm.RELATION):
        tags = dict(r.tags)
        isarea = wanted(area, "rel", tags)
        if not isarea and not wanted(route, "rel", tags): continue
        members = [(m.type, m.ref, m.role) for m in r.members if m.type == "w" or m.type == "n" and not isarea]
        relations.append(("A" if isarea else "R", r.id, tags, members))
        for t, ref, _ in members: (lines if t == "w" else points)[ref] = None

    blocks = tempfile.TemporaryFile()
    run = subprocess.Popen([pack, "build"], stdin=subprocess.PIPE, stdout=blocks)
    waiting = collections.defaultdict(list)

    def flush(letter):
        if waiting[letter]:
            run.stdin.write(letter.encode() + json.dumps({"elements": waiting.pop(letter)}, separators=(",", ":")).encode() + b"\n")

    def send(letter, element):
        waiting[letter].append(element)
        if len(waiting[letter]) >= (CHUNK if letter == "W" else 100): flush(letter)

    run.stdin.write(b"O" + json.dumps(outline(poly)).encode() + b"\n")
    broken = 0
    for o in osmium.FileProcessor(source, osmium.osm.NODE | osmium.osm.WAY).with_locations():
        if o.is_node():
            if o.id in points: points[o.id] = place(o.location)
            if o.tags and wanted(tile, "node", tags := dict(o.tags)): send("W", {"type": "node", "id": o.id, **place(o.location), "tags": tags})
            continue
        tags = dict(o.tags)
        astile, asarea = wanted(tile, "way", tags), wanted(area, "way", tags)
        if not astile and not asarea and o.id not in lines: continue
        if not all(n.location.valid() for n in o.nodes): broken += 1; continue
        shape = [place(n.location) for n in o.nodes]
        if o.id in lines: lines[o.id] = shape
        e = {"type": "way", "id": o.id, "nodes": [n.ref for n in o.nodes], "geometry": shape, "tags": tags}
        if astile: send("W", e)
        if asarea: send("A", e)
    cut = collections.Counter()
    for letter, id, tags, members in relations:
        # A piece outside the source: the app would draw half a line or half a border.
        if any((lines if t == "w" else points)[ref] is None for t, ref, _ in members): cut[letter] += 1; continue
        send(letter, {"type": "relation", "id": id, "tags": tags, "members": [
            {"type": "way", "ref": ref, "role": role, "geometry": lines[ref]} if t == "w" else {"type": "node", "ref": ref, "role": role, **points[ref]}
            for t, ref, role in members]})
    for letter in "WAR": flush(letter)
    run.stdin.close()
    if run.wait() != 0: raise SystemExit("pack failed")
    print(f"left out: {broken} ways with missing points, {cut['R']} routes and {cut['A']} borders that run out of the region")

    if os.path.exists(out): os.remove(out)
    db = sqlite3.connect(out)
    db.executescript("""
        PRAGMA page_size = 1024; PRAGMA journal_mode = OFF;
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE tile(x INTEGER, y INTEGER, partial INTEGER NOT NULL, data BLOB, PRIMARY KEY(x, y)) WITHOUT ROWID;
        CREATE TABLE route(id INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE routeTile(x INTEGER, y INTEGER, route INTEGER, PRIMARY KEY(x, y, route)) WITHOUT ROWID;
        CREATE TABLE area(id INTEGER PRIMARY KEY, level INTEGER, name TEXT, streets INTEGER, minLat REAL, minLon REAL, maxLat REAL, maxLon REAL, data BLOB);""")
    meta = {"format": "1", "region": REGION, "name": NAME, "date": date,
            "source": "https://download.geofabrik.de/europe/netherlands.html", "licence": "© OpenStreetMap contributors, ODbL 1.0, https://www.openstreetmap.org/copyright"}
    blocks.seek(0)
    while line := blocks.readline():
        h = json.loads(line); data = blocks.read(h["n"])
        c = zlib.compressobj(9, zlib.DEFLATED, -15); data = c.compress(data) + c.flush()
        if h["table"] == "region": meta["bounds"] = json.dumps(h["box"])
        elif h["table"] == "tile": db.execute("INSERT INTO tile VALUES (?,?,?,?)", (h["x"], h["y"], h["partial"], data))
        elif h["table"] == "route":
            db.execute("INSERT INTO route VALUES (?,?)", (h["id"], data))
            db.executemany("INSERT INTO routeTile VALUES (?,?,?)", [(x, y, h["id"]) for x, y in h["tiles"]])
        else: db.execute("INSERT INTO area VALUES (?,?,?,?,?,?,?,?,?)", (h["id"], h["level"], h["name"], h.get("streets"), *h["box"], data))
    db.executemany("INSERT INTO meta VALUES (?,?)", meta.items())
    db.commit(); db.close()


def lines_of(command): return subprocess.run(command, check=True, capture_output=True, text=True, encoding="utf-8").stdout.splitlines()


# Far below and above what the Dutch map holds: only a broken source or a broken builder gets outside.
LIMITS = {"ways": (1.5e6, 8e6), "countable": (5e5, 5e6), "stops": (3e4, 3e5), "tile": (10_000, 20_000), "route": (1000, 20_000), "area 8": (300, 700),
          "foot": (3e5, 4e6), "road": (5e5, 5e6), "cycle": (5e4, 2e6), "rail": (5000, 2e5), "tram": (500, 5e4), "ferry": (50, 5000),
          "route bus": (500, 15_000), "route train": (50, 3000), "route tram": (20, 500)}


def check(pack, path, raw, small=False):
    wrong = []
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    if (said := db.execute("PRAGMA integrity_check").fetchall()) != [("ok",)]: wrong.append(f"database damaged: {said[:3]}")
    size = os.path.getsize(path)
    if size > 1e9 or not small and size < 40e6: wrong.append(f"size {size / 1e6:.0f} MB")

    # Full tiles away from the edge, some of them busy.
    full = db.execute("SELECT x, y FROM tile WHERE partial = 0 AND length(data) > 100 ORDER BY length(data) DESC").fetchall()
    random.seed()
    show = set(random.sample(full[:max(1, len(full) // 20)], min(3, max(1, len(full) // 20))) + random.sample(full, min(5, len(full))))
    parts = collections.Counter()
    with tempfile.TemporaryFile() as blocks, tempfile.TemporaryFile() as said:
        def add(h, data):
            parts[h["table"]] += len(data)
            data = zlib.decompress(data, -15)
            blocks.write(json.dumps({**h, "n": len(data)}).encode() + b"\n" + data)
        for x, y, data in db.execute("SELECT x, y, data FROM tile"): add({"table": "tile", "x": x, "y": y, "show": (x, y) in show}, data)
        for id, data in db.execute("SELECT id, data FROM route"): add({"table": "route", "id": id}, data)
        for id, level, name, data in db.execute("SELECT id, level, name, data FROM area"): add({"table": "area", "id": id, "level": level, "name": name}, data)
        blocks.seek(0)
        subprocess.run([pack, "check"], check=True, stdin=blocks, stdout=said)
        said.seek(0); found = json.load(said)
    counts = found["counts"]
    one = lambda sql: db.execute(sql).fetchone()[0]
    print(f"size {size / 1e6:.1f} MB; packed " + ", ".join(f"{k} {n / 1e6:.1f} MB" for k, n in parts.items()))
    print(f"partial tiles {one('SELECT count(*) FROM tile WHERE partial = 1'):,}, empty tiles {one('SELECT count(*) FROM tile WHERE length(data) < 20'):,}, largest tile {one('SELECT max(length(data)) FROM tile') / 1e3:.0f} kB")
    print("counts: " + ", ".join(f"{k} {n:,}" for k, n in sorted(counts.items())))
    print(f"streets: {one('SELECT sum(streets) FROM area WHERE level = 8') or 0:,} in the cities, {one('SELECT count(*) FROM area WHERE streets IS NULL'):,} borders without a total")
    if not small:
        for k, (low, high) in LIMITS.items():
            if not low <= counts.get(k, 0) <= high: wrong.append(f"{k}: {counts.get(k, 0):,}")
        if one("SELECT count(*) FROM area WHERE level = 8 AND streets > 0") < 300: wrong.append("cities without streets")
    if one("SELECT count(*) FROM routeTile WHERE route NOT IN (SELECT id FROM route)"): wrong.append("route tiles without a route")
    wrong += compare(pack, raw, found["shown"])
    for w in wrong: print("::error::" + w)
    if wrong: raise SystemExit(1)
    print("all checks passed")


def compare(pack, raw, shown):
    """The shown tiles against what osmium itself cuts out of the source."""
    wrong, rules = [], selection(pack)[0]
    with tempfile.TemporaryDirectory() as d:
        def box(s): return [s["x"] * 0.03, s["y"] * 0.018, (s["x"] + 1) * 0.03, (s["y"] + 1) * 0.018]
        json.dump({"directory": d, "extracts": [{"output": f"{i}.osm.pbf", "bbox": box(s)} for i, s in enumerate(shown)]}, open(f"{d}/c.json", "w"))
        subprocess.run(["osmium", "extract", "--no-progress", "-s", "complete_ways", "-c", f"{d}/c.json", raw], check=True)
        for i, s in enumerate(shown):
            ways, stops, inner, edge, b = set(), set(), set(), set(), box(s)   # edge: ways that only touch the tile's edge, which belong to the tile next to it
            for line in lines_of(["osmium", "cat", "--no-progress", "-f", "opl", f"{d}/{i}.osm.pbf"]):
                f = {w[0]: w[1:] for w in line.split(" ")[1:]}
                kind, id = {"n": "node", "w": "way", "r": "rel"}[line[0]], int(line[1:].split(" ")[0])
                if kind == "node" and b[0] + 1e-7 < float(f["x"]) < b[2] - 1e-7 and b[1] + 1e-7 < float(f["y"]) < b[3] - 1e-7: inner.add(f"n{id}")
                text = lambda t: re.sub(r"%([0-9a-f]+)%", lambda m: chr(int(m[1], 16)), t)
                tags = {text(k): text(v) for k, v in (t.split("=", 1) for t in f.get("T", "").split(",") if t)}
                if not any(k == kind and all(key in tags and re.search(p, tags[key]) for key, p in t) for k, t in rules): continue
                if kind == "way" and f.get("N", "").count(",") > 0:
                    ways.add(id)
                    if inner.isdisjoint(f["N"].split(",")): edge.add(id)   # nodes come before ways
                if kind == "node" and b[0] < float(f["x"]) < b[2] and b[1] < float(f["y"]) < b[3]: stops.add(id)
            lost, extra = ways - edge - set(s["ways"]), set(s["within"]) - ways
            print(f"tile {i + 1}: {len(s['ways'])} ways here, {len(ways)} from osmium, {len(s['stops'])} stops here, {len(stops)} from osmium")
            if lost or extra or stops ^ set(s["stops"]): wrong.append(f"tile {s['x']},{s['y']}: lost {sorted(lost)[:5]}, extra {sorted(extra)[:5]}, stops {sorted(stops ^ set(s['stops']))[:5]}")
    if not shown: wrong.append("no tile to compare")
    return wrong


def index(path, out):
    meta = dict(sqlite3.connect(f"file:{path}?mode=ro", uri=True).execute("SELECT key, value FROM meta"))
    with open(path, "rb") as f: digest = hashlib.file_digest(f, "sha256").hexdigest()
    json.dump({"format": int(meta["format"]), "regions": [{"id": meta["region"], "name": meta["name"], "date": meta["date"], "file": os.path.basename(path),
               "bytes": os.path.getsize(path), "sha256": digest, "bounds": json.loads(meta["bounds"])}]}, open(out, "w"), indent=1)


if __name__ == "__main__":
    what, *rest = sys.argv[1:]
    {"filters": filters, "build": build, "check": check, "index": index}[what](*rest)
