"""Package existing, tested Windows x64 binaries; never build or download weights."""
import argparse
import hashlib
from pathlib import Path
import shutil
import zipfile


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    app = Path(__file__).resolve().parents[1]
    repo = app.parents[1]
    for binary in (args.exe, args.fixture):
        data = binary.read_bytes()
        pe = int.from_bytes(data[60:64], "little")
        if data[:2] != b"MZ" or data[pe:pe+6] != b"PE\0\0\x64\x86":
            raise ValueError(f"Expected Windows x64 PE binary: {binary}")
    args.out.mkdir(parents=True, exist_ok=False)
    exe = args.out / "bloodrunner.exe"
    shutil.copyfile(args.exe, exe)
    quickstart = (repo / "docs/quickstart.md").read_text(encoding="utf-8")
    quickstart = quickstart.replace(
        "../packages/", "https://github.com/servrox/bloodrunner/tree/main/packages/"
    ).replace(
        "../apps/", "https://github.com/servrox/bloodrunner/tree/main/apps/"
    )
    members = {
        "bloodrunner.exe": exe.read_bytes(),
        "bloodrunner-fixture.exe": args.fixture.read_bytes(),
        "probe.cmd": (app / "probe.cmd").read_bytes(),
        "QUICKSTART.md": quickstart.encode("utf-8"),
        "scripts/start-windows.ps1": (app / "scripts/start-windows.ps1").read_bytes(),
        "scripts/expert-profile.ps1": (app / "scripts/expert-profile.ps1").read_bytes(),
        "scripts/engine.ps1": (app / "scripts/engine.ps1").read_bytes(),
        "tests/check-chat.ps1": (app / "tests/check-chat.ps1").read_bytes(),
        "tests/live-smoke.ps1": (app / "tests/live-smoke.ps1").read_bytes(),
        "tests/native-lifecycle.ps1": (app / "tests/native-lifecycle.ps1").read_bytes(),
    }
    for name in ("llama-blood-MIT.txt", "llama-cpp-MIT.txt", "qwen4-35b-mtp-APACHE-2.0.txt"):
        members["licenses/" + name] = (app / "docs/licenses" / name).read_bytes()
    archive = args.out / "bloodrunner-windows-x64.zip"
    with zipfile.ZipFile(archive, "w") as bundle:
        for name, data in sorted(members.items()):
            entry = zipfile.ZipInfo(name, date_time=(2026, 12, 28, 0, 0, 0))
            bundle.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    with zipfile.ZipFile(archive) as bundle:
        assert bundle.testzip() is None
        assert set(bundle.namelist()) == set(members)
        assert all(bundle.read(name) == data for name, data in members.items())
    sums = "".join(f"{digest(path)}  {path.name}\n" for path in (exe, archive))
    (args.out / "SHA256SUMS.txt").write_text(sums, encoding="ascii", newline="\n")
    print(sums, end="")


if __name__ == "__main__":
    main()
