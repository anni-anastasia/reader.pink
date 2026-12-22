#!/usr/bin/env python3
"""Builds App/Tests/Fixtures/sample.epub: a small valid German EPUB 3 that exercises the reader's features."""
import pathlib, zipfile
root = pathlib.Path(__file__).resolve().parent.parent
cover = (root / "Packages/ReaderCore/Tests/ReaderAudioTests/Fixtures/cover.png").read_bytes()
para = [
    "Als Lena Brückner am Morgen die Werkstatt aufschloss, lag auf der Schwelle ein Brief ohne Absender. Sie hob ihn auf, drehte ihn um und legte ihn auf die Werkbank, zwischen Schraubenzieher und halb zerlegte Taschenuhren.",
    "„Heute nicht“, sagte sie laut. Draußen fuhr die Straßenbahn vorbei, und die Fensterscheiben zitterten leise. Es war der 3. Oktober, kurz nach acht Uhr, und z. B. der Bäcker gegenüber hatte schon geschlossen.",
    "Die Geschwindigkeitsbegrenzung auf der Uferpromenade war umstritten; die Donaudampfschifffahrtsgesellschaft hatte sich beschwert, der Verkehrsausschuss vertagte sich, und niemand wusste, wer am Ende verantwortlich sein würde.",
    "Sie zog den Mantel aus, setzte Wasser auf und wartete. Im Regal tickten elf Uhren, jede in ihrem eigenen Takt. Dr. Albers behauptete, man könne sich daran gewöhnen. Lena hatte es nie versucht.",
]
def chapter(n, title, extra=""):
    body = "".join(f"<p>{para[(i + n) % 4]}</p>\n" for i in range(18))
    return page(title, f'<h1 id="top">{n}. {title}</h1>\n{extra}{body}<h2 id="s2">Später am Tag</h2>\n<p>{para[n % 4]}</p>')
def page(title, body):
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="de" lang="de">
<head><title>{title}</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body>{body}</body></html>'''
extra = '''<p>Auf dem Umschlag stand nur ein Satz: <i xml:lang="en" lang="en">Time is a river without banks.</i><br/>Darunter ein <strong>roter</strong> Strich.<a epub:type="noteref" href="notes.xhtml#n1"><sup>1</sup></a> Mehr dazu im <a href="c3.xhtml#s2">dritten Kapitel</a>.</p>
'''
docs = {
    "cover.xhtml": page("Titelbild", '<div><img src="cover.png" alt="Titelbild"/></div>'),
    "c1.xhtml": chapter(1, "Der Brief", extra),
    "c2.xhtml": chapter(2, "Die elfte Uhr"),
    "c3.xhtml": chapter(3, "Am Ufer"),
    "notes.xhtml": page("Anmerkungen", '<h1>Anmerkungen</h1><aside epub:type="footnote" id="n1"><p>Frei erfunden.</p></aside>'),
}
names = [("c1", "Der Brief"), ("c2", "Die elfte Uhr"), ("c3", "Am Ufer")]
docs["nav.xhtml"] = page("Inhalt", '<nav epub:type="toc" id="toc"><h1>Inhalt</h1><ol>' + "".join(
    f'<li><a href="{f}.xhtml">{t}</a><ol><li><a href="{f}.xhtml#s2">Später am Tag</a></li></ol></li>' for f, t in names) + "</ol></nav>")
items = "".join(f'<item id="{k[:-6]}" href="{k}" media-type="application/xhtml+xml"{" properties=" + chr(34) + "nav" + chr(34) if k == "nav.xhtml" else ""}/>' for k in docs)
opf = f'''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id" xml:lang="de">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:uuid:7d0f3b0e-6f0c-4d8e-9d51-000000000001</dc:identifier>
<dc:title>Die Uhrmacherin</dc:title><dc:creator>Reader Beispiel</dc:creator><dc:language>de</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
<manifest>{items}<item id="css" href="style.css" media-type="text/css"/><item id="img" href="cover.png" media-type="image/png" properties="cover-image"/></manifest>
<spine><itemref idref="cover"/><itemref idref="c1"/><itemref idref="c2"/><itemref idref="c3"/><itemref idref="notes" linear="no"/></spine></package>'''
out = root / "App/Tests/Fixtures/sample.epub"
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    def put(name, data, how=zipfile.ZIP_DEFLATED):
        info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0)); info.compress_type = how
        z.writestr(info, data)
    put("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
    put("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="EPUB/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    put("EPUB/content.opf", opf)
    put("EPUB/style.css", "p { text-indent: 1.2em; margin: 0 0 0.4em; font-size: 12px; color: #000; }\nh1 { text-align: center; margin: 2em 0 1em; }")
    put("EPUB/cover.png", cover)
    for k, v in docs.items(): put("EPUB/" + k, v)
