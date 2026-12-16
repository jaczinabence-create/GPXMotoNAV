import tempfile
import unittest
from pathlib import Path
from build_uk_map import HEADER, INDEX_ENTRY, MapWriter, RECORD, verify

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

    def test_invalid_file_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"bad.gpm"
            path.write_bytes(b"not a map")
            with self.assertRaises(ValueError):
                verify(path)

if __name__ == "__main__":
    unittest.main()
