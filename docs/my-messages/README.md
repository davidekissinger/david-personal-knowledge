# myPKR · My messages

**Engineering handoff · Design 1.0 · 20 December 2026**

Add private search for an owner's phone backup to the existing myPKR application. Keep the conversation attached to its source. A person should be able to find a phrase, identify who sent it, read the nearby exchange and cite the original entry without sending anything to an AI provider.

This directory contains specifications and fictional examples. It contains no production migration, credentials, personal archive, or production authorization. The proposed interface is version 1. The application baseline is v0.5.0 at [b1692e6](https://github.com/davidekissinger/david-personal-knowledge/commit/b1692e695a362c94c4a23406bcf1dcb9b4a5ea9f).

## Use these files

| File | Purpose |
| --- | --- |
| [DESIGN.md](DESIGN.md) | Product flow, XML rules, identity, Postgres relations, authorization, queries and release controls |
| [openapi.json](openapi.json) | OpenAPI 3.1 description for search, conversation context and evidence reads on one Netlify endpoint |
| [BUILD.md](BUILD.md) | Ordered pull requests with repository paths, dependencies, acceptance checks and rollout steps |
| [TESTS.md](TESTS.md) | Search examples, failure cases, isolation checks, recovery tests and measurable performance targets |
| [fixtures](fixtures/) | Three synthetic XML backups and expected outcomes for baseline, overlap and conflicting content |

## Suggested first GitHub task

> Read AGENTS.md, docs/DESIGN.md, docs/ADR-001-MODULAR-VAULTS-AND-UPGRADES.md, docs/VAULT_FOUNDATION.md, docs/CHATGPT_IMPORT.md and this directory. Implement MM-01 and MM-02 in a feature branch, using synthetic fixtures only. Extend the existing operator process with a typed SMS Backup & Restore adapter and a dry run. Preserve each source occurrence and exact decoded text. Demonstrate rejection of unsafe input, repeat-run stability and a collision that requires review. Keep the existing ChatGPT and curated-record formats unchanged. Run the current application checks and the new Python tests. Return changed files, test results and remaining risks. Stop before any live data access, migration, production deployment or import.

## Boundaries

- Start with one approved owner and the existing personal vault. The first release is read-only and contains no send, reply, contact sync or attachment viewer.
- Keep input files, generated SQL, actual counts, hashes, real names, numbers, private receipts and screenshots with personal information outside Git, Pages, CI and deployment previews.
- Only synthetic data belongs in this public repository. Keep these docs outside the public asset directory. The build must keep its explicit allowlist.
- Adapt to any newer base commit before implementation. Inspect actual applied migrations and available capacity privately before rollout. A checked-in schema cannot establish the state of a live database.
