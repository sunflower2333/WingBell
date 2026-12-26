import io
from pathlib import Path
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

import version


class VersionTests(unittest.TestCase):
    def test_compare_numeric_releases(self):
        for old, new in [("0.1.1", "0.1.2"), ("0.1.9", "0.1.10"),
                         ("0.1.10", "0.2.0"), ("0.9.0", "1.0.0")]:
            with self.subTest(old=old, new=new):
                self.assertTrue(version.newer(new, ["v" + old, "v2.0.0-rc.1"]))
                self.assertFalse(version.newer(old, ["v" + old]))
                self.assertFalse(version.newer(old, ["v" + new, "v0.0.1"]))

    def test_increment_and_normalize(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with patch.multiple(version, APP=root / "app", IOS=root / "project.yml", SERVER=root / "server",
                                SCHEMA=root / "schema"):
                version.APP.write_text("version: 0.1.1+3\n")
                version.IOS.write_text('  MARKETING_VERSION: "0.1.1"\n  CURRENT_PROJECT_VERSION: "2"\n')
                version.SERVER.write_text('var Version = "v0.1.1"\n')
                version.SCHEMA.write_text("  version: 0.1.1\n")
                with redirect_stdout(io.StringIO()):
                    version.bump("0.2")
                self.assertEqual(version.current(), ("0.2.0", 4))
                self.assertEqual(version.IOS.read_text(),
                                 '  MARKETING_VERSION: "0.2.0"\n  CURRENT_PROJECT_VERSION: "4"\n')
                self.assertIn('"v0.2.0"', version.SERVER.read_text())
                self.assertIn("version: 0.2.0", version.SCHEMA.read_text())
                for bad in ["0.1.1", "0.2.0", "1.2.3-beta", "0.2.01"]:
                    with self.assertRaises(ValueError):
                        version.bump(bad)

    def test_build_filters_and_retry(self):
        for path, published, expected in [
            ("app/shared/src/commonMain/kotlin/App.kt", "v0.1.1", (True, False, False)),
            ("server/main.go", "v0.1.1", (False, True, False)),
            ("app/version.yaml", "v0.1.1", (True, True, False)),
            ("server/main.go", "v0.1.0", (True, True, True)),
        ]:
            stream = io.StringIO()
            with patch.object(version, "changed", return_value=[path]), \
                 patch.object(version, "current", return_value=("0.1.1", 4)), \
                 redirect_stdout(stream):
                version.plan([published])
            output = dict(line.split("=") for line in stream.getvalue().splitlines())
            self.assertEqual(tuple(output[k] == "true" for k in ("app", "server", "release")), expected)


if __name__ == "__main__":
    unittest.main()
