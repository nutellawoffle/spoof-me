# Lists pymobiledevice3 and everything it depends on, so the build packs
# each one completely: code, data files and version info.
import importlib.metadata as md, re
from packaging.requirements import Requirement
SKIP = {"tests", "test", "docs", "examples", "__pycache__", "benchmarks"}
seen, todo, args = set(), ["pymobiledevice3", "pywebview", "flask", "certifi"], []
while todo:
    name = todo.pop()
    key = re.sub(r"[-_.]+", "-", name).lower()
    if key in seen:
        continue
    seen.add(key)
    try:
        dist = md.distribution(name)
    except md.PackageNotFoundError:
        continue
    args.append("--copy-metadata=" + dist.metadata["Name"])
    tops = (dist.read_text("top_level.txt") or "").split()
    if not tops:
        tops = {f.parts[0].removesuffix(".py") for f in (dist.files or [])
                if not f.parts[0].endswith((".dist-info", ".data", ".pth"))}
    for t in tops:
        if t.isidentifier() and t not in SKIP:
            args.append("--collect-all=" + t)
    for req in dist.requires or []:
        r = Requirement(req)
        if r.marker and not r.marker.evaluate({"extra": ""}):
            continue
        todo.append(r.name)
print(" ".join(sorted(set(args))))
