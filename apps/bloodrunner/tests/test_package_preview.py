"""Offline ZIP contract. Synthetic PE headers are never executed."""
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

APP = Path(__file__).resolve().parents[1]
SCRIPT = APP / "scripts/package-preview.py"
ARCHIVE = "bloodrunner-windows-x64.zip"
FILES = (
    "probe.cmd",
    "scripts/start-windows.ps1",
    "scripts/engine.ps1",
    "scripts/expert-profile.ps1",
    "tests/check-chat.ps1",
    "tests/live-smoke.ps1",
    "tests/native-lifecycle.ps1",
    "licenses/llama-blood-MIT.txt",
    "licenses/llama-cpp-MIT.txt",
    "licenses/qwen4-35b-mtp-APACHE-2.0.txt",
)


class PreviewPackage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="preview test ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.exe = self.root / "app build.exe"
        self.fixture = self.root / "fixture build.exe"
        header = b"MZ" + bytes(58) + (64).to_bytes(4, "little") + b"PE\0\0\x64\x86"
        self.exe.write_bytes(header + b"app")
        self.fixture.write_bytes(header + b"fixture")

    def package(self, name, *extra, expected=0):
        out = self.root / name
        result = subprocess.run(
            [sys.executable, SCRIPT, "--exe", self.exe, "--fixture", self.fixture,
             "--out", out, *extra],
            cwd=self.root, capture_output=True, timeout=20,
        )
        self.assertEqual(result.returncode, expected, result.stderr)
        return out

    def test_reproducible_distribution(self):
        for name in (".env", "private.gguf", "runtime.dll"):
            (self.root / name).write_bytes(b"excluded-neighbor")
        first = self.package("first release")
        second = self.package("second release")
        assets = ("bloodrunner.exe", ARCHIVE)
        for out in (first, second):
            self.assertCountEqual([p.name for p in out.iterdir()], [*assets, "SHA256SUMS.txt"])
            sums = "".join(
                f"{hashlib.sha256((out / name).read_bytes()).hexdigest()}  {name}\n"
                for name in assets
            )
            self.assertEqual((out / "SHA256SUMS.txt").read_bytes(), sums.encode())
        for name in assets:
            self.assertEqual((first / name).read_bytes(), (second / name).read_bytes())
        self.assertEqual((first / "bloodrunner.exe").read_bytes(), self.exe.read_bytes())
        with zipfile.ZipFile(first / ARCHIVE) as bundle:
            self.assertCountEqual(bundle.namelist(), [
                *FILES, "bloodrunner.exe", "bloodrunner-fixture.exe", "QUICKSTART.md",
            ])
            self.assertIsNone(bundle.testzip())
            self.assertEqual(bundle.read("bloodrunner.exe"), self.exe.read_bytes())
            self.assertEqual(bundle.read("bloodrunner-fixture.exe"), self.fixture.read_bytes())
            for name in FILES:
                base = APP / "docs" if name.startswith("licenses/") else APP
                self.assertEqual(bundle.read(name), (base / name).read_bytes())
            launcher = bundle.read("probe.cmd")
            self.assertIn(b"cuda-probe\r\n", launcher)
            self.assertNotIn(b"\n", launcher.replace(b"\r\n", b""))
            for name in bundle.namelist():
                self.assertNotIn(b"excluded-neighbor", bundle.read(name))
                self.assertNotIn(str(self.root).encode(), bundle.read(name))

    def test_reject_invalid_inputs_before_output(self):
        self.assertFalse(self.package("flags", "--unknown", expected=2).exists())
        for binary in (self.exe, self.fixture):
            original = binary.read_bytes()
            for data in (b"MZ", original[:68] + b"\x4c\x01"):
                with self.subTest(binary=binary.name, size=len(data)):
                    binary.write_bytes(data)
                    self.assertFalse(self.package("invalid", expected=1).exists())
            binary.write_bytes(original)

    def test_preserve_existing_output(self):
        out = self.root / "existing"
        out.mkdir()
        target = out / "bloodrunner.exe"
        target.write_bytes(b"preserve")
        self.package("existing", expected=1)
        self.assertEqual(list(out.iterdir()), [target])
        self.assertEqual(target.read_bytes(), b"preserve")


if __name__ == "__main__":
    unittest.main()
