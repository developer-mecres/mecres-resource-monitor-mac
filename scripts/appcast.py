#!/usr/bin/env python3
"""Adds one release to Sparkle's appcast.xml (run by .github/workflows/appcast.yml).

    appcast.py APPCAST TAG ZIP_URL LENGTH ED_SIGNATURE PRERELEASE(true|false)

The newest 30 items are kept. A pre-release goes on the "beta" channel, so
only people who turned on "Get beta versions" are offered it. Every value is
checked and XML-escaped; anything unexpected stops the script.
"""
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
S = "{%s}" % SPARKLE
REPO_DOWNLOADS = "https://github.com/developer-mecres/mecres-resource-monitor-mac/releases/download/"
TITLE = "Mecres Resource Monitor"
KEEP = 30
TAG_RE = re.compile(r"^v(\d{4})\.(\d{2})\.(\d{2})(?:\.(\d{1,2}))?$")
SIG_RE = re.compile(r"^[A-Za-z0-9+/]{86}==$")  # 64-byte Ed25519 signature in base64


def parse_tag(tag):
    """'v2026.12.21.2' -> ('2026.12.21', '2026122102'), or ValueError."""
    m = TAG_RE.match(tag)
    if not m:
        raise ValueError("tag must look like v2026.12.21 or v2026.12.21.2: %r" % tag)
    y, mo, d, b = m.group(1), m.group(2), m.group(3), int(m.group(4) or 0)
    if not (1 <= int(mo) <= 12 and 1 <= int(d) <= 31):
        raise ValueError("bad date in tag: %r" % tag)
    return "%s.%s.%s" % (y, mo, d), "%s%s%s%02d" % (y, mo, d, b)


def empty_feed():
    rss = ET.Element("rss", {"version": "2.0"})
    ch = ET.SubElement(rss, "channel")
    ET.SubElement(ch, "title").text = TITLE
    ET.SubElement(ch, "link").text = "https://github.com/developer-mecres/mecres-resource-monitor-mac/releases"
    ET.SubElement(ch, "language").text = "en"
    return rss


def add_release(xml_text, tag, url, length, signature, prerelease):
    short, bundle = parse_tag(tag)
    if not url.startswith(REPO_DOWNLOADS + tag + "/") or any(c in url for c in "\"'<> \n"):
        raise ValueError("zip URL must be this repo's release download for %s" % tag)
    if not str(length).isdigit() or int(length) <= 0:
        raise ValueError("length must be a positive number")
    if not SIG_RE.match(signature):
        raise ValueError("signature must be a base64 Ed25519 signature")
    if prerelease not in ("true", "false"):
        raise ValueError("prerelease must be true or false")

    rss = ET.fromstring(xml_text) if xml_text and xml_text.strip() else empty_feed()
    ch = rss.find("channel")
    if ch is None:
        raise ValueError("appcast has no channel")
    # Replace an item for the same build (a re-run), never duplicate it.
    for old in ch.findall("item"):
        if old.findtext(S + "version") == bundle:
            ch.remove(old)

    item = ET.Element("item")
    ET.SubElement(item, "title").text = "Version %s%s" % (short, " (beta)" if prerelease == "true" else "")
    ET.SubElement(item, "link").text = "https://github.com/developer-mecres/mecres-resource-monitor-mac/releases/tag/" + tag
    ET.SubElement(item, S + "version").text = bundle
    ET.SubElement(item, S + "shortVersionString").text = short
    ET.SubElement(item, S + "minimumSystemVersion").text = "13.0"
    if prerelease == "true":
        ET.SubElement(item, S + "channel").text = "beta"
    ET.SubElement(item, "enclosure", {
        "url": url,
        "length": str(int(length)),
        "type": "application/octet-stream",
        S + "edSignature": signature,
    })

    items = ch.findall("item")
    for old in items:
        ch.remove(old)
    items.append(item)
    items.sort(key=lambda i: int(i.findtext(S + "version") or 0), reverse=True)
    for i in items[:KEEP]:
        ch.append(i)
    ET.indent(rss)
    return '<?xml version="1.0" encoding="utf-8"?>\n' + ET.tostring(rss, encoding="unicode") + "\n"


def main(argv):
    if len(argv) != 7:
        print(__doc__, file=sys.stderr)
        return 2
    path, tag, url, length, sig, pre = argv[1:]
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        text = ""
    out = add_release(text, tag, url, length, sig, pre)
    with open(path, "w", encoding="utf-8") as f:
        f.write(out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
