#!/usr/bin/env python3
"""Builds Localizable.xcstrings from scripts/strings.tsv (key, English, German) and checks keys used in code."""
import json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
rows = [l.split("\t") for l in (root / "scripts/strings.tsv").read_text().splitlines() if l]
assert all(len(r) == 3 for r in rows), [r for r in rows if len(r) != 3]
keys = [r[0] for r in rows]
assert len(keys) == len(set(keys)), "duplicate keys"
info = [r for r in rows if r[0].startswith("NS")]  # Info.plist texts
rows = [r for r in rows if r not in info]
unit = lambda v: {"stringUnit": {"state": "translated", "value": v}}
catalog = lambda rows: {k: {"extractionState": "manual", "localizations": {"en": unit(en), "de": unit(de)}} for k, en, de in sorted(rows)}
for name, part in (("Localizable", rows), ("InfoPlist", info)):
    (root / f"App/Resources/{name}.xcstrings").write_text(
        json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": catalog(part)}, indent=2, ensure_ascii=False) + "\n")
keys = [r[0] for r in rows]

code = "\n".join(p.read_text() for p in (root / "App/Sources").rglob("*.swift"))
prefixes = "|".join(sorted({k.split(".")[0] for k in keys}))
used = set(re.findall(r'"((?:%s)(?:\.[A-Za-z0-9]+)+)"' % prefixes, code))
ignore = {"book.page", "book.closed", "book.pages", "reader.pink", "reader.style", "reader.rsvp", "player.rate"}
missing = used - set(keys) - ignore
if missing:
    sys.exit(f"missing strings: {sorted(missing)}")
dynamic = ("mode.", "theme.", "color.", "contents.", "voice.quality.", "import.error.", "voicetest.heat.", "voicetest.issue.")
print("unused:", sorted(k for k in set(keys) - used if not k.startswith(dynamic)))
