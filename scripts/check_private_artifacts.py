#!/usr/bin/env python3
"""Check the Git index, not untracked private files, before publishing code."""
import hashlib
import re
import subprocess
import sys
from pathlib import PurePosixPath

paths = subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0")
fixtures = {
    "docs/my-messages/fixtures/base.xml": "9a3b1e095bbc96bf7e07f4656b0c2e58401d8c222b9ce0290b421f4aa0fca73c",
    "docs/my-messages/fixtures/conflict.xml": "447a771af1c922312dbc0dc5a55b014ebebd64fc528c2af02106c9b1a64eff72",
    "docs/my-messages/fixtures/overlap.xml": "535f42c07392965603b3d4d8128c9d68b56c46df3e0370a073a3566654da31a5",
}
blocked = 0
for path in filter(None, paths):
    p = PurePosixPath(path)
    name = p.name.lower()
    forbidden = (name.endswith((".zip", ".jsonl", ".pem", ".key", ".log"))
                 or name in {"chat.html", "inventory.json", "manifest.json", "rejected.json",
                             "export_manifest.json", "provenance.json", "source-receipt.json",
                             "drive-inventory.json", "verification-report.json"}
                 or (name.startswith("chatgpt-ingestion-") and name.endswith(".json"))
                 or re.fullmatch(r"conversations(?:[-_]\d+)?\.json", name)
                 or any(part in {"private-data", "private-archive", "exports", "imports"} for part in p.parts))
    content = subprocess.check_output(["git", "show", ":" + path])
    if name.endswith(".xml") or re.search(rb"<smses[ >]", content, re.I) and name.endswith((".txt", ".csv", ".json", ".html")):
        forbidden = forbidden or fixtures.get(path) != hashlib.sha256(content).hexdigest()
    forbidden = forbidden or name.endswith((".ndjson", ".sqlite", ".sqlite3", ".db"))
    forbidden = forbidden or name in {"review.json", "receipt.json"} or re.fullmatch(r"messages?-.*\.(sql|json)", name)
    forbidden = forbidden or re.search(rb"private\.stage_messages_v1\(\s*'[0-9a-f-]{36}'", content, re.I)
    forbidden = forbidden or re.search(rb"convert_from\(decode\('[a-f0-9]{64,}'", content)
    forbidden = forbidden or re.search(rb"https://chatgpt\.com/backend-api/estuary/content\?[^\s]+", content)
    if forbidden:
        blocked += 1
if blocked:
    print("Publication blocked: private archive artifacts or signed links are staged. Remove them from the Git index.", file=sys.stderr)
    sys.exit(1)
print("Git index contains no recognized private export artifacts or populated import SQL.")
