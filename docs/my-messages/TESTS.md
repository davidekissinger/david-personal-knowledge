# Acceptance tests · My messages

All fixture persons, numbers and texts are synthetic. Use the fixture manifest as the test oracle. Preserve ordinals in private receipts. A successful dry run, database commit and UI verification are separate milestones.

## Input and replay

| ID | Test | Pass condition |
| --- | --- | --- |
| I01 | Process fixtures/base.xml | 12 records, 7 SMS, 5 MMS, 10 bodies, 2 bodyless, 11 text passages. Preserve each occurrence. The two image events remain distinct. |
| I02 | Full replay of the same snapshot | No new record or passage. Existing citations and released status unchanged. A completed receipt may be reused. |
| I03 | Apply overlap.xml after base | Four observed again, one new, 13 unique messages overall. A changed contact label creates no duplicate. Do not rewrite earlier evidence. |
| I04 | Apply conflict.xml after base | Same trusted IDs with changed wording are held. Block publication and keep the original visible. |
| I05 | Alter the root count, cut off the document, duplicate a part, supply a DTD or exceed a byte limit | Stop before publication with a sanitized reason and no partial success claim. Input stays unchanged. |
| I06 | Include text/vcard, text/calendar, plain-text data attributes, JPEG and file path fields | No data payload, file URI, filename, path or contact-card contents in records, SQL payloads, logs or model input. Preserve supported text and omission markers. |
| I07 | Change role order, group membership and contact label order | From, To, CC and BCC retain source roles. Participant list positions never imply authorship. Incomplete groups stay isolated. A changed group cannot receive the old thread's context. |
| I08 | Test unknown number, short code, alphanumeric sender, placeholder, receipt status and bad date | Never guess country, intended party or successful delivery. Review incompatible status and time. Distinguish self from unknown. |
| I09 | Simulate a transport failure immediately after a batch commits | Verification finds the batch exactly once. Uncertain or mismatched results halt publication. An absent verified batch can be resumed with its same key. |
| I10 | Send a second snapshot without an existing record, then replay a withdrawn row | No inferred deletion, status change or automatic resurrection. Reused observations are audited. |

## Search and source evidence

The nine expected searches in fixtures/expected.json use one-based input ordinals. An item with ordinalsUnordered compares membership. Test ordering separately by the generated (occurred_at,record_id) tuple.

| ID | Exercise | Expected result |
| --- | --- | --- |
| S01 | Exact garden gate, oldest first | Entries 2, 3 and 7. A direction filter of sent leaves only 3. |
| S02 | Local date 2025-03-09 in America/New_York | Entries 2 through 11. This day starts at 05:00 UTC and the next starts at 04:00 UTC. Repeat on the 25-hour autumn date with separate boundary fixtures. |
| S03 | Phrase silver lantern | One result, entry 9. The phrase crosses a passage boundary. Reading both passages recovers the original string. |
| S04 | Search 30%_today and then the compass emoji in phrase mode | Each returns only 8. Percent and underscore retain their literal meaning. Embedded markup displays as harmless text. |
| S05 | Search Group rehearsal at noon. | Entry 4. Numeric part order precedes XML position when unambiguous. An LF remains in source display. |
| S06 | Attachment-only filter | Entries 5, 6 and 7. No fictitious photo descriptions or decoded contact data appear. |
| S07 | Filter by the second fixture number plus garden gate | Entry 7 matches through a participant, without implying they were the sender. |
| S08 | Set limit to one and paginate both directions through the three tied events | Each record appears once. Reject an inaccessible cursor. Restart on a changed revision. An altered cursor cannot select a different vault. |
| S09 | Open context for 2, 4 and 10 | Direct thread excludes the group. Group excludes the direct exchange. Entry 10 returns only its own evidence. The anchor occurs exactly once in each response. |
| S10 | Replay enrollment or session loss while results load | No stale rows, selections or previews after sign-out. Back returns to prior filters only for the same valid session. |

## Isolation and failure tests

Run every principal against the Netlify endpoint, direct Data API, all new RPCs, generic search/history, recent records, direct evidence lookup, source listing and Ask AI. Verify new index rows and participants independently. The test database may switch approved identities in separate rollback tests under the existing singleton model. Do not claim concurrent multi-user readiness.

| Principal or condition | Expected access |
| --- | --- |
| Confirmed, approved owner, active membership, published private source | Only their allowed rows, including explicitly scoped context. No client mutations. |
| Anonymous, unconfirmed, non-owner or wrong-vault identity | No protected data, counts or existence leaks. No client write grants. |
| Suspended vault, revoked membership, revoked source or withdrawn release | Direct and indirect reads deny access immediately. No cached preview or follow-on generation. |
| Incomplete batch or staged publication | Zero visible staging rows, child rows or message evidence. Prior publications remain visible. |
| Cross-vault FK or owner reassignment | Database rejects the operation. Tests leave no persistent identity, membership or changes. |
| Malformed JSON, unknown keys, invalid range, text beyond bounds, oversized request, unavailable database or timeout | Match openapi.json. Responses are sanitized and uncached. No outage is represented as an empty archive. |
| Provider disabled, stale evidence, synthetic text containing instructions or invalid citations | No unauthorized provider call, side effect or unsupported answer. Post-send revocation withholds the answer. |

## Release evidence

Use a synthetic set of at least 100,000 messages across multiple years. Measure the first hit, a broad term, an exact phrase, a contact/address filter, a date-only query, a no-match case, pagination, a large group and a long-body read. Run 20 warmups then 100 requests per route at five concurrent readers on a production-like plan. Record warm p50 and p95, cold starts separately, errors, explain plans and index size with synthetic data only.

Proposed warm p95 targets are 1.5 seconds for search and 1 second for context or source detail, measured end to end in the agreed test region. Require no missing or duplicate hits across stable pages and no unauthorized read. Report actual timings and investigate slower cases. No performance figures are asserted here.

The private release receipt records commit and migration IDs, parser and rules versions, scope, snapshot and batch digests, counts by disposition, citation spot checks, negative access tests, deploy identity, UI checks, rollback evidence and the reviewer. Keep dates, counts and hashes from real datasets out of GitHub. Confirm the previous record set and citations remain unchanged.
