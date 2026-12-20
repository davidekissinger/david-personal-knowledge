"""Contract examples and the search oracle are public, synthetic input."""
import json
import unittest
from pathlib import Path

from jsonschema import Draft202012Validator, FormatChecker

DOCS = Path(__file__).resolve().parents[1] / "docs/my-messages"
SPEC = json.loads((DOCS / "openapi.json").read_text())
POST = SPEC["paths"]["/api/messages"]["post"]
REQUESTS = POST["requestBody"]["content"]["application/json"]
RESPONSES = POST["responses"]["200"]["content"]["application/json"]


def schema(group):
    return Draft202012Validator({**group["schema"], "components": SPEC["components"]},
                                format_checker=FormatChecker())


class Contract(unittest.TestCase):
    def test_examples(self):
        for group in (REQUESTS, RESPONSES):
            v = schema(group)
            for action, example in group["examples"].items():
                self.assertEqual(example["value"]["action"], action)
                v.validate(example["value"])
                if group is REQUESTS:
                    self.assertFalse(v.is_valid(dict(example["value"], owner="untrusted")))

    def test_fixture_queries(self):
        v = schema(REQUESTS)
        expected = json.loads((DOCS / "fixtures/expected.json").read_text())
        self.assertTrue(expected["fictional"])
        self.assertEqual(len(expected["baseChecks"]), 9)
        for case in expected["baseChecks"]:
            v.validate(case["input"])
