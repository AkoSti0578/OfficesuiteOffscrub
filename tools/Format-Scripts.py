"""Gives every PowerShell script a byte order mark. Windows PowerShell 5.1 misreads accents without it."""
import pathlib

BOM = b"\xef\xbb\xbf"
root = pathlib.Path(__file__).resolve().parent.parent
for folder in ("src/YS.OfficeMigrator.Client", "tools", "tests"):
    for path in sorted((root / folder).rglob("*.ps*1")):
        data = path.read_bytes()
        if not data.startswith(BOM):
            path.write_bytes(BOM + data)
            print("added byte order mark:", path.relative_to(root))
