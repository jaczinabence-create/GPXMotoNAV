import tempfile
import unittest
from pathlib import Path
from build_uk_map import HEADER, INDEX_ENTRY, MapWriter, RECORD, RoadHandler, verify

class HybridMapFormatTests(unittest.TestCase):
    def test_writer_and_verifier_round_trip(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "tiny.gpm"
            writer = MapWriter(path)
            writer.add_segment(3,-0.12,51.50,-0.119,51.501)
            writer.add_segment(1,-0.10,51.52,-0.099,51.521)
            stats = writer.finish()
            result = verify(path)
            self.assertEqual(result["version"],1)
            self.assertEqual(result["records"],2)
            self.assertGreater(result["cell_references"],0)
            self.assertEqual(stats["bytes"],path.stat().st_size)

    def test_binary_layout(self):
        self.assertEqual(HEADER.size,64)
        self.assertEqual(INDEX_ENTRY.size,8)
        self.assertEqual(RECORD.size,20)

    def test_osm_xml_pipeline_and_no_false_join_across_excluded_node(self):
        import osmium
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "tiny.osm"
            source.write_text("""<?xml version="1.0" encoding="UTF-8"?>
<osm version="0.6" generator="GPXMotoNAV tests">
  <node id="1" lat="51.5000" lon="-0.1200"/>
  <node id="2" lat="51.5010" lon="-0.1190"/>
  <node id="3" lat="51.5000" lon="5.0000"/>
  <node id="4" lat="51.5020" lon="-0.1180"/>
  <way id="10">
    <nd ref="1"/><nd ref="2"/>
    <tag k="highway" v="primary"/>
  </way>
  <way id="11">
    <nd ref="1"/><nd ref="3"/><nd ref="4"/>
    <tag k="highway" v="primary"/>
  </way>
</osm>
""", encoding="utf-8")
            output = root / "tiny.gpm"
            writer = MapWriter(output)
            handler = RoadHandler(writer)
            handler.apply_file(str(source), locations=True, idx="flex_mem")
            writer.finish()
            result = verify(output)
            # One real segment survives. The second way must not bridge
            # the out-of-UK node into a fictitious long road.
            self.assertEqual(result["records"], 1)

    def test_invalid_file_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"bad.gpm"
            path.write_bytes(b"not a map")
            with self.assertRaises(ValueError):
                verify(path)

if __name__ == "__main__":
    unittest.main()
