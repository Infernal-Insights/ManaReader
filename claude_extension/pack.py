"""Build the optional local Claude Desktop extension using only the standard library."""

from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

source = Path(__file__).resolve().parent
destination = source.parent / "preview" / "ManaShelf.mcpb"
destination.parent.mkdir(exist_ok=True)
with ZipFile(destination, "w", compression=ZIP_DEFLATED) as bundle:
    bundle.write(source / "manifest.json", "manifest.json")
    bundle.write(source / "server.cjs", "server.cjs")
    bundle.write(source.parent / "assets" / "manashelf.png", "icon.png")
with ZipFile(destination) as bundle:
    if bundle.testzip() is not None:
        raise RuntimeError("Failed to verify ManaShelf.mcpb")
print(destination)
