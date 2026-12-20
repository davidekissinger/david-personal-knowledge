from pathlib import Path
import json
import sys
from tempfile import TemporaryDirectory
import unittest
from uuid import UUID
from xml.etree.ElementTree import ParseError

from defusedxml.common import DefusedXmlException

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts"))
import messages_adapter as adapter

FIX = REPO / "docs/my-messages/fixtures"
PROFILE = adapter.Profile(UUID("33333333-3333-4333-8333-333333333333"),
                          "US", "America/New_York", (), True)


def prepare_example(folder, filename="base", xml=None):
    path = folder / (filename + ".xml")
    path.write_bytes((FIX / path.name).read_bytes() if xml is None else xml.encode())
    return adapter.prepare([path], PROFILE, folder / "bundles")


def events(path):
    return [json.loads(s) for s in (path / "events.ndjson").read_text().splitlines()]


class Import(unittest.TestCase):
    def setUp(self):
        d = TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.root = Path(d.name)
        self.path, self.meta = prepare_example(self.root)
        self.rows = events(self.path)

    def test_counts(self):
        expect = json.loads((FIX / "expected.json").read_text())["base"]
        for field, count in self.meta["stats"].items():
            if field in expect and isinstance(expect[field], int):
                self.assertEqual(count, expect[field])
        self.assertEqual([r["ordinal"] for r in self.rows if r["kinds"]], [5, 6, 7])
        self.assertEqual(self.rows[3]["body"], "Group rehearsal\nat noon.")
        self.assertEqual(self.rows[6]["kinds"], ["contact"])
        self.assertNotIn("VEVTVF", str(self.rows))
        self.assertEqual(len({r["id"] for r in self.rows}), 12)
        self.assertEqual(self.rows[4]["evidence"], self.rows[5]["evidence"])
        self.assertNotEqual(self.rows[4]["provider"], self.rows[5]["provider"])

    def test_sender_and_group(self):
        self.assertEqual(self.rows[9]["quality"], "isolated")
        self.assertEqual(self.rows[0]["thread"], self.rows[2]["thread"])
        self.assertNotEqual(self.rows[0]["thread"], self.rows[3]["thread"])
        self.assertTrue(all(p["label"] is None for p in self.rows[3]["parties"]))
        self.assertEqual([p["role"] for p in self.rows[3]["parties"]], ["from", "to", "cc"])
        xml = (FIX / "base.xml").read_text().replace('type="130"', 'type="129"').replace("0143", "0144")
        altered = events(prepare_example(self.root, "altered", xml)[0])
        self.assertNotEqual(self.rows[3]["thread"], altered[3]["thread"])
        self.assertEqual(altered[3]["parties"][2]["role"], "bcc")

    def test_overlap(self):
        other = events(prepare_example(self.root, "overlap")[0])
        conflict = events(prepare_example(self.root, "conflict")[0])[0]
        self.assertEqual(self.rows[1]["evidence"], other[0]["evidence"])
        self.assertNotEqual(self.rows[1]["label"], other[0]["label"])
        self.assertEqual(self.rows[6]["provider"], conflict["provider"])
        self.assertNotEqual(self.rows[6]["evidence"], conflict["evidence"])

    def test_bad_xml(self):
        bad = ['<!DOCTYPE smses><smses count="0"/>', '<smses count="1"/>',
               '<smses count="1"><sms></sms>', '<smses count="1"><sms><sms/></sms></smses>',
               '<?xml version="1.0" encoding="utf-16"?><smses count="0"/>']
        for xml in bad:
            with self.assertRaises((adapter.ImportErrorSafe, DefusedXmlException, ParseError)):
                prepare_example(self.root, "bad", xml)
        with self.assertRaises(adapter.ImportErrorSafe):
            adapter.prepare([self.root / "base.xml"] * 2, PROFILE, self.root / "bundles")
        self.assertEqual(list((self.root / "bundles").iterdir()), [self.path])

    def test_placeholders_and_limits(self):
        content = ('<smses count="6"><sms date="1741496399000" address="1234" type="1" body="null"/>'
                   '<sms date="1741496399000" address="demo" type="1" body="verification code 012341"/>'
                   '<sms date="1741496399" type="1"/><sms date="1741496399000" type="5"/>'
                   '<mms date="1741496399000" msg_box="1"><parts><part ct="text/plain" data="abc"/>'
                   '</parts></mms><sms date="1741496399000" type="1" body="' + "a"*65537 + '"/></smses>')
        items = events(prepare_example(self.root, "edge", content)[0])
        self.assertEqual(items[0]["body"], "null")
        self.assertEqual(items[0]["parties"][0]["kind"], "short")
        self.assertEqual([x["reason"] for x in items[1:]],
                         ["sensitive", "timestamp", "unsupported_status", "data_only_text", "body_limit"])
        self.assertNotIn("012341", str(items))

    def test_offline_integrity(self):
        self.assertEqual(adapter.validate(self.path), self.meta)
        self.assertTrue(all(p.stat().st_mode & 0o077 == 0 for p in self.path.iterdir()))
        with self.assertRaises(adapter.ImportErrorSafe):
            adapter.prepare([FIX / "base.xml"], PROFILE, self.root / "bundles")
        (self.path / "events.ndjson").write_text("")
        with self.assertRaises(adapter.ImportErrorSafe):
            adapter.validate(self.path)
