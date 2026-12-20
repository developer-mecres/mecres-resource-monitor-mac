"""Tests for appcast.py. Run: python3 -I -m unittest discover -s scripts -p 'test_*.py'"""
import os
import sys
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import appcast  # noqa: E402

S = appcast.S
SIG = "A" * 86 + "=="
URL = appcast.REPO_DOWNLOADS + "v2026.12.21/Mecres-Resource-Monitor-2026.12.21.zip"


def url(tag):
    return appcast.REPO_DOWNLOADS + tag + "/Mecres-Resource-Monitor.zip"


class AppcastTests(unittest.TestCase):
    def test_parse_tag(self):
        self.assertEqual(appcast.parse_tag("v2026.12.21"), ("2026.12.21", "2026122100"))
        self.assertEqual(appcast.parse_tag("v2026.12.21.2"), ("2026.12.21", "2026122102"))
        for bad in ["2026.12.21", "v2026.12.21-beta", "v2026.13.01", "v2026.12.21.100", "v2026.1.2", "v2026.12.21;x"]:
            with self.assertRaises(ValueError, msg=bad):
                appcast.parse_tag(bad)

    def test_new_feed_with_stable_item(self):
        out = appcast.add_release("", "v2026.12.21", URL, "123", SIG, "false")
        rss = ET.fromstring(out)
        items = rss.findall("channel/item")
        self.assertEqual(len(items), 1)
        i = items[0]
        self.assertEqual(i.findtext(S + "version"), "2026122100")
        self.assertEqual(i.findtext(S + "shortVersionString"), "2026.12.21")
        self.assertEqual(i.findtext(S + "minimumSystemVersion"), "13.0")
        self.assertIsNone(i.find(S + "channel"))
        e = i.find("enclosure")
        self.assertEqual(e.get("url"), URL)
        self.assertEqual(e.get("length"), "123")
        self.assertEqual(e.get(S + "edSignature"), SIG)

    def test_prerelease_is_beta_channel(self):
        out = appcast.add_release("", "v2026.12.22", url("v2026.12.22"), "5", SIG, "true")
        i = ET.fromstring(out).find("channel/item")
        self.assertEqual(i.findtext(S + "channel"), "beta")
        self.assertIn("(beta)", i.findtext("title"))

    def test_newest_first_rerun_replaces_and_keeps_30(self):
        out = ""
        for day in range(1, 32):
            tag = "v2027.01.%02d" % day
            out = appcast.add_release(out, tag, url(tag), "1", SIG, "false")
        out = appcast.add_release(out, "v2027.01.31", url("v2027.01.31"), "2", SIG, "false")
        items = ET.fromstring(out).findall("channel/item")
        self.assertEqual(len(items), 30)
        versions = [i.findtext(S + "version") for i in items]
        self.assertEqual(versions[0], "2027013100")
        self.assertEqual(versions, sorted(versions, reverse=True))
        self.assertEqual(len(set(versions)), 30)
        self.assertEqual(items[0].find("enclosure").get("length"), "2")
        self.assertNotIn("2027010100", versions)

    def test_rejects_bad_inputs(self):
        cases = [
            ("v2026.12.21", "https://example.com/x.zip", "1", SIG, "false"),
            ("v2026.12.21", url("v2026.12.20"), "1", SIG, "false"),
            ("v2026.12.21", URL + '"><script>', "1", SIG, "false"),
            ("v2026.12.21", URL, "-1", SIG, "false"),
            ("v2026.12.21", URL, "1", "not a signature", "false"),
            ("v2026.12.21", URL, "1", SIG, "yes"),
        ]
        for c in cases:
            with self.assertRaises(ValueError, msg=str(c)):
                appcast.add_release("", *c)

    def test_main_writes_file(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "appcast.xml")
            self.assertEqual(appcast.main(["x", p, "v2026.12.21", URL, "9", SIG, "false"]), 0)
            with open(p, encoding="utf-8") as f:
                self.assertIn("sparkle:edSignature", f.read())
            self.assertEqual(appcast.main(["x"]), 2)


if __name__ == "__main__":
    unittest.main()
