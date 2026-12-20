#!/usr/bin/env python3
"""Bounded offline SMS Backup & Restore reader. No network or database client."""
from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from typing import Iterator
from uuid import UUID, uuid5
from zoneinfo import ZoneInfo

from defusedxml import ElementTree as SafeTree
import phonenumbers

from chatgpt_import import (ImportErrorSafe, canonical, file_sha, outside_repository,
                            private_dir, sha, write_json)

VERSION = "messages-v1.0"
PART_LIMIT = 200 * 1024**2
COUNT_LIMIT = 250_000
MAX_BYTES = 2 * 1024**2
ROLES = {"137": "from", "151": "to", "130": "cc", "129": "bcc"}
SENSITIVE = re.compile(
    r"(?i)\b(?:password|passcode|pin|otp|verification code|security code|one.time code|"
    r"authentication code|api[_ -]?key|access[_ -]?token|private key|ssn|patient|diagnosis|"
    r"medical record|MRN|prescription)\b|\b\d{3}-\d{2}-\d{4}\b")


def digest(obj) -> str:
    return sha(canonical(obj).encode())


@dataclass(frozen=True)
class Profile:
    stream: UUID
    region: str
    zone: str
    aliases: tuple[str, ...] = ()
    trust_mms_ids: bool = False

    def rules(self):
        ZoneInfo(self.zone)
        if self.region not in phonenumbers.SUPPORTED_REGIONS:
            raise ImportErrorSafe("Check the phone region.")
        return dict(parser=VERSION, library=phonenumbers.__version__, region=self.region,
                    zone=self.zone, aliases=digest(sorted(self.aliases)), trust=self.trust_mms_ids)


class Hold(Exception):
    """Only constant reason codes are allowed."""


def optional(text):
    return None if not text or text.strip().lower() in {"", "null", "(unknown)"} else text


def address(raw: str, region: str) -> tuple[str, str]:
    value = raw.strip()
    if re.fullmatch(r"[+]?[0-9( ).-]+", value):
        digits = re.sub("[^0-9]", "", value)
        if 1 <= len(digits) <= 6 and not value.startswith("+"):
            return "short", digits
        try:
            n = phonenumbers.parse(value, region)
            if phonenumbers.is_possible_number(n):
                return "phone", phonenumbers.format_number(n, phonenumbers.PhoneNumberFormat.E164)
        except phonenumbers.NumberParseException:
            pass
    if re.fullmatch(r"[^@\s]+@[^@\s]+", value):
        return "email", value.lower()
    return ("sender" if value.isalnum() and not value.isdigit() else "opaque"), value


def xml_rows(path: Path) -> Iterator:
    if not 0 < path.stat().st_size <= PART_LIMIT:
        raise ImportErrorSafe("Invalid part size.")
    # Validate encoding before handing bytes to the parser, including declarations
    # split across input chunks. Forbid DTDs even with no declared entities.
    with path.open("rb") as src:
        head = src.read(2048).removeprefix(b"\xef\xbb\xbf")
        if head.startswith(b"<?xml ") and (b"?>" not in head or
                re.search(br"""encoding\s*=\s*['"](?!utf-?8['"])""", head.split(b"?>")[0], re.I)):
            raise ImportErrorSafe("UTF-8 is required.")
        src.seek(0)
        import codecs
        decoder = codecs.getincrementaldecoder("utf-8")()
        for block in iter(lambda: src.read(1024**2), b""):
            if b"\0" in block:
                raise ImportErrorSafe("Unsupported encoding.")
            decoder.decode(block)
        decoder.decode(b"", final=True)
        src.seek(0)
        opened, count = [], 0
        allowed = {None: {"smses"}, "smses": {"sms", "mms"}, "mms": {"parts", "addrs"},
                   "parts": {"part"}, "addrs": {"addr"}}
        for action, node in SafeTree.iterparse(src, events=("start", "end"), forbid_dtd=True,
                                                forbid_entities=True, forbid_external=True):
            if action == "start":
                parent = opened[-1].tag if opened else None
                if len(opened) >= 12 or node.tag not in allowed.get(parent, ()):
                    raise ImportErrorSafe("Unexpected XML structure.")
                if not opened:
                    raw = node.get("count", "")
                    if not re.fullmatch(r"[0-9]{1,7}", raw) or int(raw) > COUNT_LIMIT:
                        raise ImportErrorSafe("Invalid declared count.")
                    declared = int(raw)
                opened.append(node)
            else:
                opened.pop()
                if len(opened) == 1:
                    count += 1
                    if count > declared:
                        raise ImportErrorSafe("Incorrect part count.")
                    yield node
                    opened[0].remove(node)
                    node.clear()
        if count != declared:
            raise ImportErrorSafe("Incorrect part count.")


def parties(node, cfg: Profile, incoming: bool):
    entries = []
    uncertain = False
    sms = node.tag == "sms"
    raw = optional(node.get("address"))
    aliases = {address(a, cfg.region) for a in cfg.aliases}
    if sms:
        values = [("from" if incoming else "to", raw)]
    else:
        values = [(ROLES.get(a.get("type"), "unknown"), optional(a.get("address")))
                  for a in node.findall("./addrs/addr")]
        if not values:
            values = [("unknown", optional(a)) for a in (raw or "").split("~")]
            uncertain = True
    if len(values) > 200:
        raise Hold("participant_limit")
    for role, value in values:
        if len(value or "") > 320:
            raise Hold("address_limit")
        placeholder = (value or "").lower() == "insert-address-token"
        kind, normalized = address(value, cfg.region) if value and not placeholder else ("unknown", "")
        is_self = placeholder or (kind, normalized) in aliases
        basis = ("placeholder" if placeholder else "self_alias" if is_self else
                 "unresolved" if not value else "fallback" if role == "unknown" else "explicit")
        entries.append(dict(role=role, kind=kind, normalized=normalized, address=None if placeholder else value,
                            label=None, isSelf=is_self, basis=basis))
        uncertain |= role == "unknown" or (not normalized and not is_self)
    others = {(p["kind"], p["normalized"]) for p in entries if not p["isSelf"] and p["normalized"]}
    senders = [p for p in entries if p["role"] == "from"]
    if incoming:
        uncertain |= len(senders) != 1 or any(p["isSelf"] for p in senders)
    else:
        uncertain |= any(not p["isSelf"] for p in senders) or len(senders) > 1
    if not sms and raw:
        declared = {address(a, cfg.region) for a in raw.split("~") if optional(a)}
        uncertain |= bool(declared - aliases - others)
    label = optional(node.get("contact_name"))
    if len(label or "") > 160:
        raise Hold("label_limit")
    if len(others) == 1 and not uncertain:
        for p in entries:
            if not p["isSelf"]:
                p["label"] = label
        label = label or next(iter(others))[1]
    if len(label or "") > 160:
        label = None
    return entries, sorted(others) if others and not uncertain else None, label


def content(node):
    pieces, attachments, warning = [], [], None
    if node.tag == "sms":
        text = node.get("body", "")
        if text.strip():
            pieces.append((0, 0, text))
    for i, part in enumerate(node.findall("./parts/part"), 1):
        ct = part.get("ct", "").split(";")[0].strip().lower()
        if ct == "text/plain":
            text = part.get("text")
            if not text or not text.strip() or text.strip().lower() == "null":
                if part.get("data"):
                    raise Hold("data_only_text")
                if text and text.strip():
                    warning = "null_placeholder"
                continue
            pieces.append((i, part.get("seq"), text))
        elif ct not in {"application/smil", "application/smil+xml"}:
            kind = ct.split("/")[0]
            attachments.append(kind if kind in {"image", "audio", "video"} else
                               "contact" if "vcard" in ct else "calendar" if "calendar" in ct else "other")
    seq = [int(v) if re.fullmatch(r"\d{1,9}", str(v)) else -1 for _, v, _ in pieces]
    if seq and min(seq) >= 0 and len(set(seq)) == len(seq):
        pieces.sort(key=lambda p: int(p[1]))
    return pieces, sorted(attachments), warning


def event(node, cfg: Profile, snapshot: str, part: int, ordinal: int) -> dict:
    if sum(len(k.encode()) + len(v.encode()) for x in node.iter() for k, v in x.items()) > MAX_BYTES:
        raise Hold("size_limit")
    sms = node.tag == "sms"
    code = node.get("type" if sms else "msg_box")
    if code not in ("1", "2") or (not sms and node.get("m_type") not in (None, "128", "132")):
        raise Hold("unsupported_status")
    ms = node.get("date", "")
    if not re.fullmatch(r"[0-9]{12,13}", ms) or not 315532800000 <= int(ms) < 4102444800000:
        raise Hold("timestamp")
    incoming = code == "1"
    direction = "received" if incoming else "sent"
    people, peers, label = parties(node, cfg, incoming)
    pieces, attachments, warning = content(node)
    text = "\n".join(p[2] for p in pieces) or None
    subject = optional(node.get("sub")) if not sms else None
    if len((text or "").encode()) > 65536 or len(subject or "") > 1000:
        raise Hold("body_limit")
    if SENSITIVE.search((text or "") + "\n" + (subject or "")):
        raise Hold("sensitive")
    identities = sorted((p["role"], p["kind"], p["normalized"], p["isSelf"]) for p in people)
    evidence = digest([node.tag, ms, direction, identities, [p[2] for p in pieces], subject, attachments])
    provider = None
    if not sms and cfg.trust_mms_ids and optional(node.get("m_id")) and optional(node.get("tr_id")):
        provider = digest(["mms", node.get("m_id"), node.get("tr_id")])
    record = str(uuid5(cfg.stream, canonical([snapshot, part, ordinal])))
    thread = str(uuid5(cfg.stream, canonical(["participants", peers]))) if peers else record
    ref = uuid5(cfg.stream, snapshot)
    locator = f"Backup {ref} · part {part} · entry {ordinal} · {node.tag.upper()}"
    if not sms and pieces:
        locator += " · text parts " + ", ".join(str(p[0]) for p in pieces)
    if len(locator) > 360:
        raise Hold("locator_limit")
    item = dict(part=part, ordinal=ordinal, channel=node.tag, direction=direction,
                ms=ms, body=text, label=label or ("Sender unknown" if incoming else "Recipient unknown"),
                subject=subject, locator=locator, parties=people, kinds=sorted(set(attachments)),
                counts=dict(Counter(attachments)), evidence=evidence, provider=provider,
                thread=thread, quality="resolved" if peers else "isolated", id=record,
                slot=digest([node.tag, ms, direction]), warning=warning)
    if len(canonical(item).encode()) > 240_000:
        raise Hold("detail_limit")
    return item


def prepare(paths: list[Path], cfg: Profile, output: Path):
    paths = [outside_repository(p) for p in paths]
    root = private_dir(output)
    rules = cfg.rules()
    manifest = []
    for i, p in enumerate(paths, 1):
        if not p.is_file() or p.stat().st_size > PART_LIMIT:
            raise ImportErrorSafe("Invalid part.")
        manifest.append(dict(part=i, size=p.stat().st_size, sha256=file_sha(p)))
    if not paths or len({p["sha256"] for p in manifest}) != len(paths):
        raise ImportErrorSafe("Missing or duplicate part.")
    snapshot = digest(manifest)
    target = root / snapshot
    if target.exists():
        raise ImportErrorSafe("Snapshot already prepared. Validate the existing bundle.")
    stats, fingerprints, trusted = Counter(), Counter(), Counter()
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        work = Path(tmp)
        with (work / "events.ndjson").open("x", encoding="utf-8") as out, \
                (work / "review.ndjson").open("x", encoding="utf-8") as review:
            for part, path in enumerate(paths, 1):
                count = 0
                for count, node in enumerate(xml_rows(path), 1):
                    stats["seen"] += 1
                    if stats["seen"] > COUNT_LIMIT:
                        raise ImportErrorSafe("Job exceeds record limit.")
                    stats[node.tag] += 1
                    stats["ignoredDataAttributesWithValue"] += sum(bool(x.get("data")) for x in node.iter())
                    try:
                        if len(node.findall("parts")) > 1 or len(node.findall("addrs")) > 1:
                            raise Hold("duplicate_container")
                        item = event(node, cfg, snapshot, part, count)
                        fingerprints[item["evidence"]] += 1
                        if item["provider"]:
                            trusted[item["provider"]] += 1
                        stats["withBody" if item["body"] else "withoutBody"] += 1
                        stats["bodyPassages"] += (len(item["body"] or "") + 2399) // 2400
                        stats[item["direction"]] += 1
                        stats[item["quality"]] += 1
                        if item["warning"]:
                            review.write(canonical([part, count, item["warning"]]) + "\n")
                    except Hold as e:
                        item = dict(part=part, ordinal=count, reason=str(e))
                        stats["held"] += 1
                        review.write(canonical([part, count, str(e)]) + "\n")
                    out.write(canonical(item) + "\n")
                    sent = node.get("date_sent")
                    # This file stays local, even for eligible messages.
                    if "reason" not in item and (sent or node.tag == "mms"):
                        review.write(canonical([part, count, "source", node.get("date"), sent,
                            [p.get("seq") for p in node.findall("./parts/part")]]) + "\n")
                if file_sha(path) != manifest[part-1]["sha256"]:
                    raise ImportErrorSafe("Input changed during inspection.")
                manifest[part-1]["count"] = count
        stats["possibleRepeats"] = sum(n-1 for n in fingerprints.values())
        if not stats["seen"]:
            raise ImportErrorSafe("No records.")
        meta = dict(snapshot=snapshot, stream=str(cfg.stream), parts=manifest, rules=rules, stats=dict(stats),
                    repeated=sorted(k for k, n in fingerprints.items() if n > 1),
                    conflicts=sorted(k for k, n in trusted.items() if n > 1),
                    files={p.name: file_sha(p) for p in work.iterdir()})
        write_json(work / "manifest.json", meta)
        for p in work.iterdir():
            p.chmod(0o600)
        work.rename(target)
    return target, meta


def validate(path: Path):
    root = private_dir(path)
    meta = json.loads((root / "manifest.json").read_text())
    key = digest([{k: x[k] for k in ("part", "size", "sha256")} for x in meta["parts"]])
    if key != meta["snapshot"] or root.name != key or meta["rules"]["parser"] != VERSION:
        raise ImportErrorSafe("Wrong snapshot or parser.")
    for f in ("events.ndjson", "review.ndjson"):
        p = root / f
        if p.is_symlink() or p.stat().st_mode & 0o077 or file_sha(p) != meta["files"][f]:
            raise ImportErrorSafe("Bundle verification failed.")
    return meta
