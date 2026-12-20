# Design specification · My messages

**Decision proposed for myPKR · Personal Knowledge Record**  
**Scope** — Search SMS and MMS from a compact SyncTech XML backup inside one existing vault. Preserve the phone evidence as historical correspondence. All endpoint, table and feature names in this document are proposed unless identified as existing.

## 1. Product behavior

The owner opens **My messages**, filters by a person or number, narrows a date range and searches. Selecting a result shows its conversation at the matching message. Opening **View source** displays the exact decoded wording, the recorded time, the participant evidence and a locator into the privately retained compact input. Back returns to the same result and filters.

| Surface | Behavior |
| --- | --- |
| My record | Retain the current record list. Add a link to My messages. Keep phone messages out of generic recent records, generic search and ordinary AI evidence selection by default. |
| My messages | Use the existing compact rows, navy and teal palette, automatic dark theme and accessible expansion controls. Show an optional query, All words or Exact phrase, person or address, inclusive local dates, Received or Sent, SMS or MMS, and an attachment indicator filter. Defaults are all channels, both directions and newest first. |
| Results | Show one row per message even if several passages match. Include local date and time, direction, participant label, channel, literal text preview and attachment state. Escape source content. Highlight only text nodes. Offer Oldest first, Load more and Clear filters. Never equate a page length with the total. |
| Conversation | Center the selected row, show up to 10 earlier and 10 later messages initially, in chronological order. Offer earlier and later windows. Preserve the highlighted result. Clearly label context outside the search dates or filters. Stop at an uncertain thread boundary. |
| View source | Display the complete reassembled message, recorded timestamp with zone, original direction, appropriate participant roles, snapshot reference, XML ordinal and relevant part ordinals. Distinguish phone labels from verified identities. Mark missing media and bodyless records. |
| My sources | Show the private upload source, last verified coverage, a review-needed flag and media limitations. Keep individual unresolved rows private to the operator. Keep hidden or failed batches out of the published counts. Provide operator instructions for export, withdrawal and deletion requests. |
| Ask AI | Separate follow-on after search passes. Start only from explicit message selections. The owner reviews the exact excerpts before approving one external request. |

### States and accessibility

- No published import shows “No message backup has been added.” A search with no matches shows “No matching messages in this backup.” Neither state claims completeness of phone history.
- While loading, keep the prior view inert, announce progress politely and discard stale requests. Clear data on sign-out, vault loss and pagehide, including pending results, selected evidence and expanded text. Revalidate before redisplay after pageshow.
- A bodyless message reads “No plain-text body in this backup.” An attachment marker reads “Attachment listed. Content omitted.” Never invent a caption. A contact with an unresolved sender reads “Sender unknown.”
- Leaving the time filters empty includes all eligible dates. Reject reversed dates and invalid zones. Restore focus to the result after leaving context. Support keyboard navigation, text resizing, screen reader labels, visible focus and single-column controls down to 360 CSS pixels. Do not encode message data in the URL or browser storage.

## 2. Architecture and integration

| Existing component | Proposed change |
| --- | --- |
| GitHub repository and asset build | Add a messages module to the current vanilla JS shell. Extend the explicit allowlist in scripts/build.mjs. Keep import tools, documentation and tests outside dist. No second application. |
| Private operator workflow | Extend the owner-checked offline preparation, validation, receipt and verification workflow with a format-specific adapter. Input stays off the website. Reuse common guardrails without pretending XML is a ChatGPT export or a curated record bundle. |
| Netlify Functions | Add a read-only POST /api/messages using the current connect(), resolveVault(), readJson(), json() and AppError conventions. Authenticate with the current caller and publishable key. Reuse /api/answer only for the later approved evidence path. |
| Supabase | Extend the existing source → record → passage model with message identity, participants, release visibility and indexed search. Keep one active approved owner, composite vault keys and invoker-rights reads. |
| Private source storage | Retain the original backup and compact XML separately in owner-controlled storage. Use an opaque snapshot key and a 1-based locator into the compact copy. No permanent public or signed download URLs. |

The existing knowledge route returns up to 20 matching passages. Its HTTP parser caps JSON at 16,384 bytes. Reuse both limits on the existing route. The messages route uses the same byte cap but paginates message results separately. A backup never travels through a Netlify function. Keep the existing small personal capture workflow intact. There is no browser upload, new browser write grant, hosted queue or unattended sync in this design.

### Trust flow

1. The operator runs a private parser and dry run outside every Git worktree. Only a reviewed, eligible manifest enters bounded SQL transactions. The database independently verifies the approved owner and active vault on every batch.
2. A verified release makes new messages readable in one small transaction. The browser presents the caller token. Netlify authenticates the confirmed user, checks app approval and resolves the active owner vault from the server.
3. Supabase RPCs enforce visibility and filter by that vault before ranking or limiting rows. A result opens by stable record ID. Every read repeats the authorization and visibility checks.
4. Keyword, phrase and context reads end at the owner. Only the later Ask AI action can send a bounded, previewed evidence set to the provider.

## 3. Input contract and evidence

**Supported input.** A complete UTF-8 SyncTech SMS Backup & Restore XML with one smses root. One backup may have ordered parts, each a complete XML file. Require a private manifest listing each part, size, digest, declared count, order, parser version, stream alias, default phone region and time zone. Distinguish a compact copy from its original. Record the original hash only when checked independently. Never claim that a digest of the compact file authenticates the original.

**Parser.** Stream completed top-level records and clear their nodes. Reject DTDs, external entities, nested unexpected records, malformed XML, truncated input, unsupported encodings and count mismatches. Use a maintained hardened XML reader with entity resolution disabled. Apply configurable byte, depth and record limits before processing. Proposed compact profile limits are 200 MiB per part, depth 12, 250,000 occurrences per job, 2 MiB of decoded content per occurrence and 64 KiB of UTF-8 display body per message. Reject an oversized document or quarantine an oversized row with a private reason. Never silently truncate or resolve an external link. Ignore embedded instructions and never log raw fields.

| Input | Transformation |
| --- | --- |
| sms.body | Use decoded attribute text. Preserve capitalization, internal whitespace, quotes, punctuation, emoji and line breaks. Treat empty or whitespace-only text as bodyless. Preserve a literal SMS saying “null”. |
| mms.parts.part | Read text/plain from the text attribute. Preserve per-part order and raw seq in the private manifest. Use numeric sequence when complete, distinct and nonnegative for text parts, otherwise XML order. Join multiple parts with one LF, preserving boundaries. Treat blank and exporter null placeholders as absent. Flag ambiguous placeholders and retain their locator. |
| Other parts | Ignore SMIL layout. Classify images, audio, video, vCards, calendar and other file parts by category only. Discard every data attribute regardless of MIME type, including text/*, plus paths, URIs and attachment filenames. Keep an omission marker and counts. A text/plain part containing only data requires review. |
| date, date_sent | Use the primary date in epoch milliseconds for recorded time. Persist as timestamptz with millisecond fidelity. Preserve the raw date and optional date_sent separately. Do not replace receipt time with sending time. Reject implausible units or missing time to review. Ignore formatted display dates for ordering. |
| sms.type, mms.msg_box | 1 is received and 2 is sent. Other values and receipt-only MMS require a separate status or quarantine. Never infer delivery or that a draft was sent. |
| sms.address | Counterparty address. Preserve its source representation for evidence. Normalize phone numbers using a pinned phone library and the operator-confirmed region. Keep short codes, emails, alphanumeric senders and opaque IDs in distinct namespaces. No last-seven-digit matching. |
| mms.addrs.addr | Map 137 to From, 151 to To, 130 to CC and 129 to BCC. Resolve self only from insert-address-token or privately confirmed account aliases. An incoming group sender must have one clear From entry. Never assign a sender from a list of recipients. |
| address, contact_name | A tilde-separated MMS address is fallback evidence. Preserve RCS identifiers as opaque where present. Use (Unknown) as missing. A group label can contain fewer names than participants. Never pair names and addresses by list position. |
| Source identity | Keep a private part number, 1-based top-level ordinal, element kind and 1-based source part positions. The display locator can read “Backup A · part 1 · entry 4 · MMS · text part 2.” Do not count passages as messages. |

**Subject and privacy.** Subject is optional evidence and separate from body. Body-only search in v1 ignores subjects. Never treat a missing body as proof that nothing was sent. Keep raw source facts apart from later contact edits. Do not ingest unreviewed protected records, credentials, private keys or authentication codes into the personal pilot. Apply a private allow/exclude review by scope and sensitivity before creating SQL. Flag uncertain cases for review. Do not infer consent or a complete screen from pattern detection. Retain only ordinals and reason codes for excluded entries in the private receipt.

## 4. Identity, repeat imports and publication

Use three separate keys, all scoped to the approved vault and logical phone stream.

1. **Snapshot** — SHA-256 of the canonical ordered part manifest, including each verified byte digest and size. File names and preparation time are outside this identity. The same snapshot under the same parser and rules version must verify as already processed.
2. **Occurrence** — snapshot, part number and top-level ordinal. Keep a private crosswalk for every occurrence, including those that resolve to a previously imported message. Use the locator to find source evidence. Match across backups with the message identity below.
3. **Message** — an opaque permanent record ID and stable external key. Prefer trusted provider IDs scoped by stream and kind only after verifying uniqueness and stability. Device-local _id and msg_id values are hints. Derive a fallback fingerprint over canonical UTF-8 JSON with kind, original epoch ms, direction, normalized endpoints and roles, decoded text parts, subject and non-layout attachment descriptors. Exclude mutable names, read state, display timestamp and ordinal. Persist the key version. Do not expose fingerprints as public links.

For deterministic encoding, use sorted object keys, ordered text parts, sorted role/address tuples preserving multiplicity, explicit nulls, UTF-8 without BOM, no insignificant JSON spaces and no lossy case changes to the evidence. Keep a separate immutable evidence digest. Quoting or renaming a contact must not change the event identity.

| Condition | Required behavior |
| --- | --- |
| First snapshot | Preserve separate occurrences, including same-second and same-text sends. Assign stable distinct keys to indistinguishable first-seen occurrences by first snapshot and occurrence key. Flag possible duplicates. Do not collapse by content alone. |
| Matching provider identity and evidence | Reuse the visible record. Append an observation for the later snapshot. Preserve original label and citation. |
| Missing reliable ID | Reuse only an unambiguous one-to-one fingerprint match in the same stream with compatible evidence. Require review for competing matches, conflicting identifiers, changed participants, or metadata-only media collisions. Distinct trustworthy provider IDs remain distinct. |
| Same trusted identity with changed evidence | Hold the new row as a conflict. Preserve the original and show a private comparison to the operator. No silent overwrite or automatic new key. |
| Protected or withdrawn record | Preserve closed, deleted, superseded and withdrawn states. Never reactivate a prior item by replaying a file. Absence in a later export is not deletion. |
| Ambiguous conversation | Keep valid content searchable with an isolated conversation key. Suppress neighboring records and explain why. Do not merge different groups or guessed aliases. |

A direct thread key includes the logical stream, confirmed self profile and normalized counterparty. An SMS and one-to-one MMS can share a thread. Group keys include the exact stable non-self participant set and any trustworthy provider conversation identifier. Split when membership changes. Do not infer a missing participant or combine separate conversations that cannot be distinguished. Self, sender and participant labels have separate provenance.

### Import transaction protocol

- **Dry run** inventories parts and computes counts, exceptions, collision candidates and exclusions. Before each batch, lock the approved-owner binding, check confirmed Auth user, active membership and vault, private non-revoked source and matching stream. Serialize work per stream using a transaction-scoped advisory lock. Keep timeouts bounded.
- **Plan** one release with stable batch IDs, byte totals and expected record, passage and participant digests. Default to at most 200 occurrences and 1 MiB of complete encoded SQL per transaction, whichever is reached first. Measure final UTF-8 payload after encoding. Do not split an event between transactions. A single oversize event goes to review.
- **Stage** new records against a hidden release. Commit each batch with its observations and audit row. Every batch has a unique key and expected digest. A retry with different content stops. Verify committed rows and their byte content before proceeding. On an ambiguous result, check the same receipt once. Unknown or inconsistent state stops further writes.
- **Reconcile** every input occurrence exactly once. Parsed = new + reused + excluded + held. Classify held reasons privately. Verify text reconstruction, missing payloads, source keys, parent relationships, no extras and no broken links. A structural error or unresolved conflict blocks publication. A separately reviewed exclusion changes the plan, never the input.
- **Publish** only a reconciled, reviewed release in one short transaction. Recheck owner, source, expected batch count and receipts while locked. Set release state, advance the source generation and record the final receipt together. The last successful generation remains visible through a failed run. No login or live data updates are part of this specification.
- **Confirm** with authenticated search, context and source readback. Store separate database and UI results privately. A prepared file, committed batch, site deploy or matching count alone does not prove searchable content.

## 5. Supabase design

Use additive, reviewed migrations against the actual baseline. Adopt existing UUID primary keys and composite ownership foreign keys. Recheck constraint names, record types, policies, existing search functions, imports and grants in an isolated environment before generating a migration. The names below describe the target contract. Never change a production policy merely to make a test pass.

| Relation | Proposed keys and contents |
| --- | --- |
| public.sources · existing | One private source per confirmed logical stream. Use existing type upload, external_id messages-v1/{opaque stream id}, display name My messages and metadata.importer = messages-v1. Store only an opaque visibility revision token in additional public source metadata. Change this token atomically on publication, withdrawal and visibility changes. Never create a new source for each file. Keep separate sources distinct. |
| public.message_releases · new | id UUID, source_id, vault_id, owner_id, generation bigint, state staging / published / withdrawn, published_at and nullable withdrawn_at. Unique source/generation. Composite reference to sources. No private input paths, hashes or error bodies in this table. |
| public.records · extend | One record per eligible message, including bodyless items. record_type phone_message, nullable message_release_id, stable external_id, occurred_at, author label where known, safe title, version and canonical evidence digest. Require release ID exactly for phone_message. Composite FK to the same source, vault and owner release. Preserve all existing records. |
| public.passages · existing | Exact decoded body, sliced at up to 2,400 Unicode code points with zero-based ordinal. Avoid breaking grapheme clusters where practical. Concatenate with no inserted separator and verify against the body digest. Each citation includes compact locator and code-point span [start,end). Bodyless items have zero text passages. |
| public.message_index · new | record_id PK plus vault_id, owner_id, source_id, thread_id, thread_quality, occurred_at, channel, direction, normalized_body, search_vector, has_attachment, attachment_kinds, body_state, optional subject, locator and participant display label. Derived text is sensitive. Never return the search vector or duplicate index text. |
| public.message_participants · new | record_id, vault_id, owner_id, position, role, address_kind, address_normalized, source_address, label, label_normalized, is_self and provenance. PK (record_id,position). Leave the participant label null when mapping is unsafe. Keep group label search distinct from a confirmed sender. |
| private.message_streams · new | Source binding, stream configuration version, private self-alias references, active generation counter and parser version. Do not expose this table through the Data API. |
| private.message_occurrences · new | Snapshot key, stream, part and ordinal, parsed digest, optional record FK, disposition, safe reason, batch key. Unique on stream/snapshot/part/ordinal. Support many occurrence links per record. No raw body for excluded items. |
| private.message_batches · new | Stable job and batch keys, expected and committed digest, counts and status. Include release and import run references. Keep the complete per-job manifest and any sensitive diagnostics in the private operator archive. |
| public.import_runs · existing | Audit per release batch using existing statuses and fields. Use private receipts for detailed states. Client visibility must not reveal held content, staging details or private paths. |

**Parent integrity.** Add unique keys including all referenced columns where a composite FK needs them. A record release reference includes (message_release_id, source_id, vault_id, owner_id). A message index row must reference the same record, vault, owner and source. A participant must reference that exact indexed record, vault and owner. Enforce immutable bindings. Check the denormalized recorded time against its parent in the same write. Do not infer ownership from payload fields. Add foreign keys and checks without changing legacy keys used by PostgREST embeds.

**Access.** Keep the existing approved-owner predicate, confirmed-user check and active membership on a non-suspended vault. For each new public table, enable RLS, revoke default grants, grant authenticated SELECT only where necessary and bind policies to auth.uid(), approval, active membership, private source and non-revocation. An authenticated role alone is insufficient. Revoke default EXECUTE from PUBLIC, anon and authenticated on new functions, then grant only intended invoker RPCs to authenticated. Set an empty search path and qualify objects. Private operational tables have no app grants or client policies. Never ship operator credentials, database connection strings or service keys to the app.

**Visibility before filtering.** Add a restrictive records policy requiring a visible published release for phone messages. Protect passages via the visible parent record. Apply the same dependency to participants and indexes. Release policies may look up the visible source and vault, never the child records. Keep policy dependencies acyclic. Verify privileges and policies by direct REST/RPC as well as the UI. Anonymous, wrong owner, revoked, suspended, source-revoked, unpublished, withdrawn and deleted states all fail closed. Existing active and closed records remain readable subject to policy.

**Default isolation.** Filter phone_message in both generic search RPCs before scoring and LIMIT, in recentRecords() before its 30-row cap, and in ordinary Ask AI evidence selection. Keep generic evidence reads from reaching message IDs via a source-blind path. Use the dedicated message read for these IDs. Include published messages in source-level counts with separate labels. Feature flags govern discovery. Hiding navigation does not revoke access. Confirm direct authenticated owner reads are intended for published data. Revocation and withdrawal must work independently of Netlify.

### Indexes and retrieval

- Build a GIN index over a stored tsvector using an explicit simple configuration on the whole derived body. For All words, use the same configuration and plainto_tsquery with bound parameters. Require all searchable tokens in one message. Do not interpret user input as SQL, regex or query operators.
- Define normalization once in the database for source index and query. Apply Unicode NFC, lowercase under the chosen database collation and collapse whitespace runs to a single space with boundary trim. Preserve all punctuation, accents and emoji. Reconstruct the original from passages for display. Never use folded text as a quotation.
- Exact phrase means a contiguous literal normalized substring of one body, including punctuation. Use escaped LIKE with a fixed escape character or equivalent literal matching. Never treat percent, underscore or backslash as wildcards. Profile pg_trgm GIN acceleration for substring and label filters. Require a benchmark and explicit extension review before enabling it. Test short terms and emoji without useful trigrams. Report timeout with a narrower-search prompt, never an empty result.
- Address search is canonical exact equality. Person search matches normalized captured names or the recorded group label, separately from text. Use EXISTS so multiple recipients do not duplicate hits. AND every supplied filter. A direction or date-only query includes bodyless rows. A text query excludes them.
- Create B-tree indexes for (vault_id,owner_id,occurred_at DESC,record_id DESC), the equivalent with thread_id before time, and (vault_id,owner_id,address_normalized,record_id). Index foreign keys and test policy predicates. Avoid one index per optional filter. Measure space for original passages, derived text, GIN, WAL and staging before importing. Use sanitized EXPLAIN (ANALYZE, BUFFERS) on synthetic data.
- Day filters are inclusive in an IANA timezone. Convert the first local midnight and the midnight after the last selected local date to UTC, then apply a half-open range. Do not add 24 hours in UTC. Sort by (occurred_at,record_id), both descending for newest or both ascending for oldest.
- Publish and withdrawal advance a monotonic source visibility version. For multiple streams, derive a vault-wide revision from the ordered visible source IDs and public opaque revision tokens in the invoker RPC. The RPC never reads private counters. Public cursors carry only a visible anchor ID and this opaque revision. Validate both and recheck the anchor under all filters. Authorize the anchor again on each request. Clear the cursor whenever filters change. A mismatched revision or stale cursor returns 409 and restarts on owner request.
- Suggested RPCs are public.search_messages_v1, public.message_context_v1 and public.read_message_v1. Use SECURITY INVOKER. Validate bounds in SQL as well as in the function. Each RPC resolves the caller vault internally. Never accept an owner, vault, source URL or other backend target. Context is limited to the authorized thread and source. Each read uses one consistent statement snapshot for visibility, revision and payload.

## 6. Netlify contract

The normative payloads and example responses are in [openapi.json](openapi.json). One POST endpoint, **/api/messages**, serves only search, context and read. Use netlify/functions/messages.mts with the current TypeScript default handler, path declaration and error conventions. The body is a plain JSON object. Reject extra keys. Keep search terms and participants out of URLs.

| Action | Contract |
| --- | --- |
| search | Query or one narrowing filter is required. Text is 1–500 Unicode code points. Allow one emoji with Exact phrase. Reject tokenless All words queries with actionable feedback. Default newest and 25 rows, maximum 50. Retrieve limit + 1 to decide whether to return next. Snap previews to the match when possible and cap at 240 code points. |
| context | Accept only a visible record ID, revision and counts. Default 10 records per side, maximum 20. Always include the anchor once and return chronological summaries. Use the earliest or latest row as a new anchor for more, then remove overlap by record ID. An unresolved thread yields only the anchor. |
| read | Use a visible message ID and revision. Return full decoded text or null, safe participant details and citations, with passage IDs for later evidence selection. No attachment bytes or private storage links. The display body cap is enforced during ingestion. |

1. Gate the endpoint with PK_MESSAGES_ENABLED in the current Functions context. A disabled route returns 404. Reject unsupported methods, origins and content types. Use the existing streamed 16 KiB request limit and a proposed 512 KiB response cap. At staging, enforce the OpenAPI bounds on each returned field, a maximum of 200 parties, 64 citation spans, subject length and actual serialized detail size. Hold an oversized record for review. Never truncate a supposedly complete source response. Detect oversized responses and return a controlled error.
2. Use connect(request, readEnv), then resolveVault(client.call). Pass only validated arguments to the matching RPC through client.call with the existing user's bearer. Recheck effective visibility on every page. Use the current public project key. Ignore neither Auth lookup failures nor unavailable vault responses.
3. Use no-store, nosniff, no-referrer and noindex. Preserve same-origin protections. Return sanitized errors and a request ID. Never log payloads, bodies, identifiers, private input names, labels, query text, contact numbers or upstream details. Log action, status, latency bucket and coarse result-count bucket only. Use the same controls for telemetry and preview builds.
4. Reject wrong input with 400, missing session with 401, denied approval with 403, hidden/missing records with identical 404, stale view with 409, oversize with 413, unsupported type with 415 and rate limit with 429. Distinguish temporary outage (503) and timeout (504). Do not return successful empty lists for errors.
5. Keep npm run check, dist, netlify/functions and esbuild. Preserve the current Content Security Policy. A preview that uses a separate Supabase URL needs a context-specific CSP restricted to that preview origin. Never reuse production owner tokens, data or AI keys in previews. With no isolated backend, keep the preview disabled and run synthetic integration tests locally.

## 7. Optional Ask AI release

Ship ordinary search first. Keep the messages AI feature disabled independently of ordinary search and the existing provider flag. Add a source-specific evidence selection mode to the existing answer pipeline only after isolation tests pass. Permit at most eight deliberately selected accessible passage IDs total. Never automatically include the thread, contact directory, neighboring rows or unmatched passage text. Display the exact provider-bound text, attribution, provider, model, question, quoted ranges and omitted context. Preserve the existing excerpt bound of 1,400 characters, showing truncation and allowing the owner to select the relevant span.

Bind the preview fingerprint to the question, actor, effective vault, generation, model, provider, passage IDs, ranges, wording, citations and included decision context. Redact irrelevant numbers and addresses in the preview and submit that same projection. Generate only after explicit single-request approval. Re-fetch and check identity, authorization, flags, fingerprint and evidence immediately before sending and again before showing the answer. Reject stale evidence. Explain that already transmitted data cannot be recalled. Treat message text as untrusted quoted material. No tool actions or communication. Validate citation IDs and literal quotations. Say “earliest match found” for partial evidence. Compute counts or chronology using complete filtered queries, never from eight selected passages.

## 8. Retention, rollback and open verification

A source withdrawal must remove access from listing, search, context, read, generic evidence and AI. Withdraw the affected release in the database first, advance the revision, disable the route and verify every path. Retain earlier unaffected releases. Do not automatically promote observations from unverified reimports. Preserve releases on which later records depend or review those dependencies before withdrawal. A previous app deploy alone cannot remove database access.

Provide an owner-operated export of readable text, timestamps, participant roles, omissions, locators and a versioned manifest. For separately authorized deletion, remove dependent index copies, participant data, citations or decision links under an explicit dependency plan, caches and raw material within the approved scope. Keep minimal non-content suppression markers only under an agreed retention policy. Disclose backup expiry and external-provider constraints. Never assume cancellation or omission is consent to purge. Document retention, storage location, capacity, recovery procedure and the owner's inclusion scope before live import.

**Review references**

- [myPKR source baseline](https://github.com/davidekissinger/david-personal-knowledge/tree/b1692e695a362c94c4a23406bcf1dcb9b4a5ea9f) including the vault foundation, import guide, answer checks and product ADR.
- [SyncTech XML format](https://www.synctech.com.au/sms-backup-restore/fields-in-xml-backup-files/) and [Python XML security](https://docs.python.org/3/library/xml.html).
- [Netlify Functions API](https://docs.netlify.com/build/functions/api/) and [Netlify Functions overview](https://docs.netlify.com/build/functions/overview/).
- [Supabase RLS](https://supabase.com/docs/guides/database/postgres/row-level-security), [Data API grants](https://supabase.com/docs/guides/api/securing-your-api) and [full text search](https://supabase.com/docs/guides/database/full-text-search).
- [PostgreSQL 17 query parsing](https://www.postgresql.org/docs/17/textsearch-controls.html) and [trigram indexing](https://www.postgresql.org/docs/17/pgtrgm.html).
