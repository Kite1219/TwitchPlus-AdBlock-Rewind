"""Update only the embedded JavaScript in the unsigned v1.6 Standard IPA."""
from hashlib import sha256
from pathlib import Path
from zipfile import ZipFile
import copy
import sys

base, output = map(Path, sys.argv[1:])
if sha256(base.read_bytes()).hexdigest() != "ec8463890542d22bd0051f48aa04338baf8f1680c4d15c79982fcfe046bea1d0":
    raise ValueError("Expected the published v1.6 Standard IPA")
source = (Path(__file__).resolve().parents[1] / "src/PlaylistEngine.js").read_text(encoding="utf8")
# Preserve the embedded MIT notice, Mach-O offsets and the terminating NUL.
script = ("\n".join(line for line in source.splitlines() if not line.lstrip().startswith("//")) + "\n").encode()
with ZipFile(base) as z:
    name, = (p for p in z.namelist() if p.endswith("/Frameworks/TwitchAdBlock.dylib"))
    original = z.read(name)
    start = original.index(b"// Derived from Twitch AdBlock HQ")
    end = original.index(b"\0", start)
    if len(script) > end-start:
        raise ValueError("Script exceeds reserved space")
    updated = original[:start] + script.ljust(end-start) + original[end:]
    with ZipFile(output, "x", allowZip64=True) as dest:
        for info in z.infolist():
            dest.writestr(copy.copy(info), updated if info.filename == name else z.read(info))
    with ZipFile(output) as built:
        if built.namelist() != z.namelist():
            raise ValueError("Member list changed")
        for member in z.namelist():
            if built.read(member) != (updated if member == name else z.read(member)):
                raise ValueError(member)
        print("Verified",len(z.namelist()),"entries, changed only",name)
print(sha256(output.read_bytes()).hexdigest(),output)
