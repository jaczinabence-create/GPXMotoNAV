#!/usr/bin/env python3
"""Build a compact, spatially indexed GPXMotoNAV road map from an OSM PBF.

Full UK build trigger marker.

The ESP32 reads only nearby grid cells; it never parses PBF or loads the UK map
into RAM. Format is little-endian and documented in README.md.
"""
from __future__ import annotations
import argparse, json, math, sqlite3, struct, tempfile
from datetime import datetime, timezone
from pathlib import Path

try:
    import osmium
except ImportError as exc:
    raise SystemExit("Missing dependency: install with python -m pip install osmium") from exc

MAGIC = b"GPMUKMAP"
VERSION = 1
HEADER = struct.Struct("<8sHHffffHHHIIII14s")
INDEX_ENTRY = struct.Struct("<II")
RECORD = struct.Struct("<B3xiiii")
BOUNDS = (-8.75, 2.10, 49.80, 60.95)
CELL_MDEG = 10
MAX_SEGMENT_METRES = 160.0
ROAD_CLASSES = {
    "motorway": 3, "motorway_link": 3, "trunk": 3, "trunk_link": 3,
    "primary": 2, "primary_link": 2,
    "secondary": 1, "secondary_link": 1, "tertiary": 1,
    "tertiary_link": 1, "unclassified": 1,
    "residential": 0, "living_street": 0, "service": 0,
    "road": 0, "track": 0,
}
BLOCKED = {"no", "private", "restricted"}

def inside(lon, lat):
    min_lon, max_lon, min_lat, max_lat = BOUNDS
    return min_lon <= lon <= max_lon and min_lat <= lat <= max_lat

def distance_metres(lon1, lat1, lon2, lat2):
    mean_lat = math.radians((lat1 + lat2) * 0.5)
    dx = (lon2 - lon1) * 111320.0 * math.cos(mean_lat)
    dy = (lat2 - lat1) * 111320.0
    return math.hypot(dx, dy)

class MapWriter:
    def __init__(self, output):
        self.output = Path(output)
        self.min_lon, self.max_lon, self.min_lat, self.max_lat = BOUNDS
        self.cell_size = CELL_MDEG / 1000.0
        self.cols = math.ceil((self.max_lon - self.min_lon) / self.cell_size)
        self.rows = math.ceil((self.max_lat - self.min_lat) / self.cell_size)
        self.cell_count = self.cols * self.rows
        self.record_count = 0
        self.tmp = tempfile.TemporaryDirectory(prefix="gpxmotonav-map-")
        root = Path(self.tmp.name)
        self.records_path, self.refs_path = root / "records.bin", root / "refs.bin"
        self.records = self.records_path.open("wb")
        self.db = sqlite3.connect(root / "cells.sqlite")
        self.db.execute("PRAGMA journal_mode=OFF")
        self.db.execute("PRAGMA synchronous=OFF")
        self.db.execute("PRAGMA temp_store=FILE")
        self.db.execute("CREATE TABLE refs(cell INTEGER NOT NULL, rid INTEGER NOT NULL, PRIMARY KEY(cell,rid)) WITHOUT ROWID")

    def _cell(self, lon, lat):
        x = min(self.cols - 1, max(0, int((lon - self.min_lon) / self.cell_size)))
        y = min(self.rows - 1, max(0, int((lat - self.min_lat) / self.cell_size)))
        return x, y

    def add_segment(self, road_class, lon1, lat1, lon2, lat2):
        if not (inside(lon1, lat1) and inside(lon2, lat2)):
            return
        pieces = max(1, math.ceil(distance_metres(lon1, lat1, lon2, lat2) / MAX_SEGMENT_METRES))
        for part in range(pieces):
            t0, t1 = part / pieces, (part + 1) / pieces
            a_lon, a_lat = lon1 + (lon2-lon1)*t0, lat1 + (lat2-lat1)*t0
            b_lon, b_lat = lon1 + (lon2-lon1)*t1, lat1 + (lat2-lat1)*t1
            if not (inside(a_lon, a_lat) and inside(b_lon, b_lat)):
                continue
            rid = self.record_count
            self.records.write(RECORD.pack(road_class, round(a_lat*1e7), round(a_lon*1e7),
                                           round(b_lat*1e7), round(b_lon*1e7)))
            self.record_count += 1
            x0, y0 = self._cell(min(a_lon,b_lon), min(a_lat,b_lat))
            x1, y1 = self._cell(max(a_lon,b_lon), max(a_lat,b_lat))
            self.db.executemany("INSERT OR IGNORE INTO refs VALUES (?,?)",
                                [(y*self.cols+x, rid) for y in range(y0,y1+1) for x in range(x0,x1+1)])
            if self.record_count % 50000 == 0:
                self.db.commit()

    def finish(self):
        self.records.flush()
        self.records.close()
        self.db.commit()
        ref_count = self.db.execute("SELECT COUNT(*) FROM refs").fetchone()[0]
        index = [(0,0)] * self.cell_count
        with self.refs_path.open("wb") as refs:
            current_cell, start, count = -1, 0, 0
            for cell, rid in self.db.execute("SELECT cell,rid FROM refs ORDER BY cell,rid"):
                if cell != current_cell:
                    if current_cell >= 0:
                        index[current_cell] = (start,count)
                    current_cell, start, count = cell, refs.tell()//4, 0
                refs.write(struct.pack("<I",rid))
                count += 1
            if current_cell >= 0:
                index[current_cell] = (start,count)
        index_bytes = b"".join(INDEX_ENTRY.pack(*entry) for entry in index)
        refs_offset = HEADER.size + len(index_bytes)
        records_offset = refs_offset + ref_count*4
        header = HEADER.pack(MAGIC, VERSION, HEADER.size, *BOUNDS, CELL_MDEG,
                             self.cols, self.rows, self.record_count, ref_count,
                             refs_offset, records_offset, b"\0"*14)
        self.output.parent.mkdir(parents=True, exist_ok=True)
        with self.output.open("wb") as out:
            out.write(header)
            out.write(index_bytes)
            for source in (self.refs_path, self.records_path):
                with source.open("rb") as stream:
                    while chunk := stream.read(1024*1024):
                        out.write(chunk)
        self.db.close()
        self.tmp.cleanup()
        return {"records":self.record_count,"cell_references":ref_count,
                "grid":f"{self.cols}x{self.rows}","bytes":self.output.stat().st_size}

class RoadHandler(osmium.SimpleHandler):
    def __init__(self, writer):
        super().__init__()
        self.writer, self.ways_seen = writer, 0

    def way(self, way):
        highway = way.tags.get("highway")
        road_class = ROAD_CLASSES.get(highway)
        if road_class is None:
            return
        if any(way.tags.get(key, "").lower() in BLOCKED for key in ("access","motor_vehicle","motorcycle")):
            return
        previous = None
        for node in way.nodes:
            if not node.location.valid():
                previous = None
                continue
            current = (node.location.lon, node.location.lat)
            # Never join two in-bounds points across an omitted out-of-bounds
            # node: that would create fictitious roads across sea/borders.
            if previous is not None and inside(*previous) and inside(*current):
                self.writer.add_segment(road_class, previous[0], previous[1],
                                        current[0], current[1])
            previous = current
        self.ways_seen += 1

def verify(path):
    path = Path(path)
    size = path.stat().st_size
    with path.open("rb") as f:
        raw = f.read(HEADER.size)
        if len(raw) != HEADER.size:
            raise ValueError("Map header is truncated")
        (magic,version,header_size,min_lon,max_lon,min_lat,max_lat,cell_mdeg,
         cols,rows,record_count,ref_count,refs_offset,records_offset,_) = HEADER.unpack(raw)
        if magic != MAGIC or version != VERSION or header_size != HEADER.size:
            raise ValueError("Unsupported map magic/version/header")
        if not cols or not rows or cols*rows > 2_000_000:
            raise ValueError("Invalid spatial grid dimensions")
        expected_refs = HEADER.size + cols*rows*INDEX_ENTRY.size
        expected_records = refs_offset + ref_count*4
        expected_size = records_offset + record_count*RECORD.size
        if refs_offset != expected_refs or records_offset != expected_records:
            raise ValueError("Invalid index/data offsets")
        if size != expected_size:
            raise ValueError(f"File size mismatch: {size} != {expected_size}")
        f.seek(HEADER.size)
        previous_end = 0
        for _ in range(cols*rows):
            entry = f.read(INDEX_ENTRY.size)
            if len(entry) != INDEX_ENTRY.size:
                raise ValueError("Truncated cell index")
            offset,count = INDEX_ENTRY.unpack(entry)
            if count and (offset < previous_end or offset+count > ref_count):
                raise ValueError("Cell reference range is invalid")
            if count:
                previous_end = offset+count
        f.seek(refs_offset)
        for _ in range(ref_count):
            raw_id = f.read(4)
            if len(raw_id) != 4 or struct.unpack("<I",raw_id)[0] >= record_count:
                raise ValueError("Invalid record reference")
        return {"version":version,"grid":f"{cols}x{rows}","records":record_count,
                "cell_references":ref_count,"bytes":size,
                "bounds":[min_lon,max_lon,min_lat,max_lat]}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--verify", type=Path)
    args = parser.parse_args()
    if args.verify:
        print(json.dumps(verify(args.verify),indent=2))
        return
    if not args.input or not args.output:
        parser.error("--input and --output are required unless --verify is used")
    writer = MapWriter(args.output)
    handler = RoadHandler(writer)
    print(f"Reading OSM PBF: {args.input}",flush=True)
    handler.apply_file(str(args.input),locations=True,idx="flex_mem")
    stats = writer.finish()
    details = verify(args.output)
    manifest_path = args.output.with_suffix(args.output.suffix + ".json")
    manifest = {
        "product": "GPXMotoNAV UK offline road map",
        "format": "GPMUKMAP",
        "format_version": VERSION,
        "generated_utc": datetime.now(timezone.utc).isoformat(),
        "source": "https://download.geofabrik.de/europe/united-kingdom-latest.osm.pbf",
        "source_extract": args.input.name,
        "bounds": details["bounds"],
        "grid": details["grid"],
        "records": details["records"],
        "cell_references": details["cell_references"],
        "map_bytes": details["bytes"],
        "record_bytes": RECORD.size,
        "index_entry_bytes": INDEX_ENTRY.size,
        "cell_size_degrees": CELL_MDEG / 1000.0,
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\\n", encoding="utf-8")
    print(f"Processed {handler.ways_seen:,} road ways",flush=True)
    print(stats,flush=True)
    print(f"Manifest: {manifest_path}",flush=True)
    print(details,flush=True)

if __name__ == "__main__":
    main()
