"""Gives every PowerShell script a byte order mark. Windows PowerShell 5.1 misreads accents without it."""
import pathlib

BOM = b"\xef\xbb\xbf"
root = pathlib.Path(__file__).resolve().parent.parent
for folder in ("src/YS.OfficeMigrator.Client", "src/YS.OfficeMigrator.App/Tools", "installer", "tools", "tests"):
    for path in sorted(p for p in (root / folder).rglob("*.ps*1") if not {"bin", "obj"} & set(p.parts)):
        data = path.read_bytes()
        if not data.startswith(BOM):
            path.write_bytes(BOM + data)
            print("added byte order mark:", path.relative_to(root))
