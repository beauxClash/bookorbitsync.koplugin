"""Writes small test EPUBs with generated covers into the folder given, as
Author/Title/Title.epub. Some leave the cover out, so placeholders are tested."""
import os
import struct
import sys
import zipfile
import zlib

BOOKS = [
    # title, author, series, index, cover pattern (None: no cover)
    ("The Quiet Lighthouse", "Mara Lind", "Coastline", 1, 0),
    ("A Field Guide to Rain", "Mara Lind", "Coastline", 2, 1),
    ("Tides Remember", "Mara Lind", "Coastline", 3, 2),
    ("Orbit of Small Things", "Jon Ekberg", None, None, 3),
    ("The Cartographer's Daughter", "Jon Ekberg", None, None, 4),
    ("Winter Without Snow", "Ines Vahl", None, None, 5),
    ("Glass Orchard", "Ines Vahl", None, None, None),
    ("Night Train to Aster", "Teodor Brun", None, None, 6),
    ("Salt and Copper", "Teodor Brun", None, None, 7),
    ("Letters from the Lowlands", "Ana Reis", None, None, None),
]


def png(width, height, pattern):
    """A greyscale cover: a band, stripes or rings, different per pattern."""
    rows = []
    for y in range(height):
        row = bytearray([0])
        for x in range(width):
            if pattern % 4 == 0:
                v = 40 if (y // 60) % 2 else 200
            elif pattern % 4 == 1:
                v = 230 - int(190 * y / height)
            elif pattern % 4 == 2:
                v = 30 if ((x - width // 2) ** 2 + (y - height // 2) ** 2) // 9000 % 2 else 220
            else:
                v = 60 if (x + y) // 50 % 2 else 180
            if height * 0.62 < y < height * 0.80:
                v = 255 - (pattern * 23) % 120
            row.append(v)
        rows.append(bytes(row))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b""))


def epub(path, n, title, author, series, index, pattern):
    cover_item = cover_meta = series_meta = ""
    if pattern is not None:
        cover_item = '<item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>'
        cover_meta = '<meta name="cover" content="cover"/>'
    if series:
        series_meta = (f'<meta property="belongs-to-collection" id="s">{series}</meta>'
                       f'<meta refines="#s" property="collection-type">series</meta>'
                       f'<meta refines="#s" property="group-position">{index}</meta>'
                       f'<meta name="calibre:series" content="{series}"/><meta name="calibre:series_index" content="{index}"/>')
    description = (f"{title} is a small book written for testing. It follows a quiet main character through "
                   "a changing landscape, and it is long enough to need a few lines on the book page. " * 3)
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/content.opf", f'<?xml version="1.0" encoding="UTF-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf"><dc:identifier id="id">urn:uuid:00000000-0000-4000-8000-0000000000{n:02d}</dc:identifier><dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language><dc:date>{2010 + n}</dc:date><dc:description>{description}</dc:description>{cover_meta}{series_meta}<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>{cover_item}</manifest><spine><itemref idref="c1"/></spine></package>')
        z.writestr("OEBPS/nav.xhtml", '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol><li><a href="c1.xhtml">One</a></li></ol></nav></body></html>')
        z.writestr("OEBPS/c1.xhtml", f'<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1><p>{"It only needs to open. " * 40}</p></body></html>')
        if pattern is not None:
            z.writestr("OEBPS/cover.png", png(300, 450, pattern))


root = sys.argv[1]
for n, (title, author, series, index, pattern) in enumerate(BOOKS):
    folder = os.path.join(root, author, title)
    os.makedirs(folder, exist_ok=True)
    epub(os.path.join(folder, title + ".epub"), n, title, author, series, index, pattern)
