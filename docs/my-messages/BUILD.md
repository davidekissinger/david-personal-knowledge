# Delivery plan · My messages

Use each MM item as one issue with a reviewable pull request. The order below is a proposal. MM-02 and MM-03 can proceed independently after MM-01. MM-08 is optional and must not delay manual search. No issue authorizes live import, customer onboarding or changes to the singleton approval gate.

## MM-01 · Freeze the interface and test dataset

**Lead** — Application maintainer. **Depends on** — None.

- Read the root AGENTS.md and implementation guides. Compare the working branch with the source baseline. Record any incompatible contract privately before adapting the proposal.
- Add this directory under docs, leaving public and dist untouched. Pin fixture expectations, verify the three example request/response pairs and prohibit extra request keys. Add test-only validation to the existing checks.
- Protect CI and git staging from real XML, JSONL, manifest, raw SQL payloads and private profile inputs. Scope the synthetic XML exception to these named fixtures. Test the publish allowlist.
- **Done when** the baseline app checks pass, all examples validate and a manifest of built assets contains no fixture or private data.

## MM-02 · Prepare a private backup offline

**Lead** — Import engineer. **Depends on** — MM-01.

- Introduce scripts/messages_adapter.py with a typed adapter alongside the current scripts/chatgpt_import.py. Extract shared private-directory, manifest and owner-guard utilities only with regression coverage. Do not pass SMS data into the ChatGPT parser.
- Provide dry-run, validate, plan, verify and resume modes under the same operator workflow. No live write switch in the parser. Keep the XML, normalized events, rejection reasons and SQL outside Git. Default directories to 0700 and files to 0600 on supported private storage. Never print message bodies.
- Include deterministic event/occurrence mapping and a private review report. Validate missing addresses, alternate MIME types, ambiguous senders, timestamp units and multi-part text. Make changed parser rules explicit in every plan.
- **Done when** base, overlap, replay, conflicting payload, corrupt input, group identity and protected-record tests pass. The dry run makes no network calls. A repeat with the same configuration produces identical keys and content.

## MM-03 · Enforce staged visibility in Postgres

**Lead** — Database engineer. **Depends on** — MM-01.

- Inspect actual constraints, grants, exposed schemas, foreign keys, current policies, security mode of RPCs, extension availability and the current migration ledger in a disposable environment. Use the normal Supabase CLI migration workflow and review its generated SQL.
- Add the release, index, participant and private receipt relations and nullable legacy-safe binding per DESIGN.md. Maintain existing PostgREST relationships. Enforce activation on publication for every child. Add new indexes, role grants, restrictive policies and invoker RPCs. Keep old clients functional.
- Update generic search RPCs and recent access paths to exclude phone messages before limiting. Keep existing search/history and source revocation semantics. Verify no RLS cycles. Extend tests/vault_isolation.sql with a separate messages rollback suite.
- **Done when** direct REST, RPC and child-table reads deny all prohibited cases in TESTS.md. Both identities pass separately under the singleton gate. Existing records and hashes remain unchanged. Review database advisors and explain new findings.

## MM-04 · Stage, reconcile and publish a release

**Lead** — Import and database engineers. **Depends on** — MM-02, MM-03.

- Add the message-specific renderer to the existing private, verified operator import workflow. Reuse the owner confirmation check, private-source check, advisory lock, bounded batches and receipts. Do not change the small curated capture format or its transaction semantics.
- Prepare record, passage, participant, index and observation writes together. Extend audit coverage to held items. Separate retry, verification and publication. Keep released content unchanged when a later snapshot fails.
- **Done when** replay adds zero records, a renamed contact retains the same event, same-time repeats survive, a conflict blocks publication and failure between commits resumes without exposing staged results. Demonstrate withdrawal, export and an owner-authorized deletion rehearsal using synthetic records.

## MM-05 · Expose authenticated read operations

**Lead** — Functions engineer. **Depends on** — MM-03 and the synthetic seed from MM-01.

- Add lib/messages.mts and netlify/functions/messages.mts. Implement [openapi.json](openapi.json) with source-aware SQL, exact filters, context windows, strict validation, uniform errors and no response caching. Preserve lib/http.mts and lib/backend.mts contracts for other features.
- In lib/backend.mts, exclude phone_message from recentRecords before its cap. In netlify/functions/knowledge.mts, protect direct passage access. Check lib/answers.mts for any search fallback or decision path that could retrieve excluded content.
- Use PK_MESSAGES_ENABLED scoped to Functions and off by default. Add a bounded, authenticated feature discovery signal to the existing vault response or use the disabled 404 state. Preserve /api/vault's no-target-input contract. Keep any configuration change scoped and tested.
- **Done when** the network and auth cases pass, no client-controlled target is accepted, a stale cursor returns 409 and every response including errors uses no-store.

## MM-06 · Build the search and conversation UI

**Lead** — Frontend engineer. **Depends on** — MM-01, MM-05. Mock the contract before the API lands.

- Use public/index.html, public/app.js, public/styles.css and a new public/messages.js. Reuse public/list-ui.js conventions. Add the new module explicitly to scripts/build.mjs. Reuse session invalidation and dark mode.
- Implement filters, accessible results, citation drawer, context navigation, viewport restoration, status messages and error recovery. Keep state in memory, render untrusted source text safely, clear it on sign-out and ignore out-of-order results. Do not add a web uploader.
- **Done when** all nine fixture searches, contextual reading, date rollover, no-body presentation, keyboard flow, narrow screens and stale-session tests pass. The release has no provider network requests.

## MM-07 · Prove isolation and launch search

**Lead** — Release owner. **Depends on** — MM-04, MM-05, MM-06.

1. Confirm the intended project is healthy. Compare the deployed commit, migrations, role grants, Auth owner, source revocation, capacity, recovery point, restoration path, endpoint visibility and actual production protection. Keep the site login and the database owner gate distinct.
2. Rebuild from a clean checkout with Node 22.16+ and the lockfile. Run npm ci and npm run check. Run the existing Python importer suite and new Python tests, rollback-only SQL isolation tests and API/browser tests. Confirm the shipped directory remains dist. Use synthetic data exclusively in a restricted preview.
3. Review additive migrations, verify a recoverable backup and record pre-release fingerprints privately. Deploy the database additions first with all releases hidden. Deploy compatible Netlify code with both new capabilities disabled. Verify old search, sign-in, decision and evidence flows.
4. On an authorized private import, dry-run the complete manifest. Review inclusion rules and held rows. Verify a small representative in-scope pilot, publish it and test owner reads. Run the full reviewed snapshot against that same stream with deduplication and fresh reconciliation. Never assume the pilot has been deleted.
5. Enable search in the intended Functions context, redeploy, inspect the published commit and verify through the real owner UI. Recheck a signed-out request, a non-owner test, context and source locators. Keep provider access disabled. Capture a private receipt and an aggregate operational status with no archive details in GitHub.
6. **Done when** owner search is confirmed, all prohibited reads fail, no unresolved counts remain, initial performance targets are met or deviations reviewed, and rollback has been rehearsed.

### Rollback order

Cut database visibility first by withdrawing the affected publication and rotating the revision token. If multiple releases are affected, restrict the whole source through the authorized operator process. Verify direct access denial. Disable the search flag and redeploy the last compatible build. Keep audit receipts private. Roll back schema only after dependent data and clients are reconciled. Do not drop live records or restore the entire database to fix a UI problem.

## MM-08 · Add optional message evidence to Ask AI

**Lead** — Evidence and privacy reviewers. **Depends on** — Search release and independent approval of the provider boundary.

Change public/answers.js, lib/answers.mts and netlify/functions/answer.mts behind a separate PK_MESSAGES_AI_ENABLED flag, with the existing PK_AI_ENABLED flag still required for generation. Extend the approved evidence flow only. Include excerpt offsets and exact redaction projections. Revalidate before and after generation. Preserve current limits, citation validation and provider-off behavior. No automatic sending, persistent answers or implicit promotion into saved facts.

**Done when** revocation, stale selection, quote integrity, redaction, injected instructions and provider-off cases pass with a mock provider. Enabling the feature, provider cost or a real request remains a separate decision.
