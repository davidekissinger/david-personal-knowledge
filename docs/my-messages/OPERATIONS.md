# My messages · Operator guide

Version 0.6.0 adds read-only message search. Deployment, a private import and enabling search are separate operations. Existing capture, generic search and Ask AI use their original formats. The ordinary evidence path excludes phone messages. The optional message-to-AI workflow has no implementation in this release.

## Reproduce the checks

Use Node 22.16 or later, Python 3.12 and a new disposable PostgreSQL 17 cluster with pgcrypto. Run from the repository root. Install Python dependencies into a dedicated virtual environment outside the checkout.

    npm ci
    npm run check
    python3 -m pip install -r tests/requirements-messages.txt
    python3 -m unittest discover -s tests -p 'test_*.py'
    python3 scripts/check_private_artifacts.py

For a fresh, isolated local server, set PGPORT and PGUSER for that local cluster. The following bootstrap creates mock Auth objects in an empty database. Never run it on a hosted project. Use the real Supabase stack separately for Auth, grants and PostgREST validation.

    export PGHOST=127.0.0.1
    createdb messages_test
    export PGDATABASE=messages_test
    psql -X -v ON_ERROR_STOP=1 -f tests/messages_local_bootstrap.sql
    for f in supabase/migrations/*.sql
    do
      psql -X -v ON_ERROR_STOP=1 -f "$f" || exit 1
    done
    psql -X -v ON_ERROR_STOP=1 -f tests/vault_isolation.sql
    python3 tests/messages_db_check.py
    python3 -m playwright install chromium
    MY_MESSAGES_BROWSER=1 python3 tests/messages_db_check.py

The last command also accepts CHROMIUM pointing to an installed Chromium executable. It serves the built assets through intercepted browser requests. The credential exchange is synthetic and the message reads use real PostgreSQL RPCs in a rolled-back fixture transaction. Node tests exercise the Functions handlers with mock upstream responses. These tests do not establish live Supabase, Netlify, provider, or recovery readiness.

## Release boundary

Confirm the exact target project, healthy status, backup and restore point, capacity and applied vault migration. Inspect actual objects, extension schemas, grants, exposed schemas, source revocation, effective privileges, advisors, owner approval and active membership. Review production site protection separately. Non-production site login settings do not determine production access. Never attach production credentials to a test preview.

Review the three new migrations as a set. Install in filename order through the established operator migration process before enabling the Functions flag. The first migration introduces storage, access policies and isolation from generic search. The second creates the read RPCs. The third adds the private staging and verification workflow. Do not apply any populated SQL as a migration.

Keep PK_MESSAGES_ENABLED unset or false until owner verification. Ensure the build publishes only dist. Validate app configuration, login, existing record search, evidence, decisions and the old import flow. Use authenticated test clients against an isolated Supabase project for direct table, view and RPC checks in TESTS.md. Check the Data API embed using the named passages_record_owner_fk relationship. Execute permission on private operator functions must be denied. Confirm the branch deploy and the production deploy independently.

## Private preparation

Use a private encrypted working directory outside every Git checkout and outside public or shared sync folders. On POSIX use a 0077 umask and a 0700 directory. Install scripts/requirements-messages.txt there. The offline adapter reads compact UTF-8 SMS Backup & Restore XML. It never sends data or connects to the database. Only test fixtures are permitted in Git. Copy those fixtures to a private temporary location for rehearsals.

Set PRIVATE to that directory. Retain the original backup separately. The generated receipt covers the compact XML only. A private profile.json contains one opaque, stable UUID per logical phone stream, a confirmed phone region, a valid time zone and any confirmed self addresses. Example for a fictional rehearsal follows.

    {
      "stream": "33333333-3333-4333-8333-333333333333",
      "region": "US",
      "zone": "America/New_York",
      "aliases": [],
      "trust_mms_ids": false
    }

Never reuse the example stream for a real collection. The trust setting is false unless a private review establishes that the combination of m_id and tr_id is stable. The synthetic fixtures deliberately enable it. Keep that choice, the aliases and parser rules fixed across snapshots. Unexpected changes stop staging. Retain the source files in the specified order.

    umask 077
    python3 scripts/messages_adapter.py dry-run "$PRIVATE/compact.xml" \
      --profile "$PRIVATE/profile.json" --output "$PRIVATE/bundles"

For multiple complete parts supply all input paths before the flags. The result prints aggregate counters, snapshot key and manifest digest. Set BUNDLE to the snapshot directory beneath bundles. It includes the part hashes and counts, normalized eligible events, exception reasons and source ordering. This directory contains sensitive text. Keep all status output private. A repeat should use the original verified directory.

    python3 scripts/messages_adapter.py validate "$BUNDLE"

Review the original backup, import scope, ambiguous groups, participants, omitted media and eligible texts locally. A keyword screen cannot ensure that a private collection is appropriate for import. Exclude sensitive records and unreviewed material. Use a reviewed pilot subset before a complete job. For a pilot, prepare a separate compact snapshot containing the reviewed sample and keep its source locator mapping. Exclusions on an existing snapshot will not be silently undone by replay.

Create review.json privately with the exact manifest digest from dry-run, approved set to true only after review, and exclude containing every excluded one-based part and entry. An empty array means all remaining eligible rows were reviewed. Two example exclusions follow.

    {"manifest":"REVIEWED_MANIFEST_DIGEST","approved":true,"exclude":["1:3","1:9"]}

Set OWNER to the independently verified confirmed owner UUID. No application enrollment or password is involved.

    python3 scripts/messages_adapter.py plan "$BUNDLE" --owner "$OWNER" --review "$PRIVATE/review.json"

Set PLAN to the resulting sql- directory. The receipt contains the release ID, stream, ordered batch digests and file checksums. Check the plan locally.

    python3 scripts/messages_adapter.py verify "$PLAN"

## Stage, reconcile and release

Use a dedicated authorized operator connection with secrets in the existing private credential manager. Disable statement and parameter capture for private input wherever required. Review error logging, backups and terminal history first. Encoded SQL still contains private data. Keep it off shared screens, CI, tickets, chat and deployment logs.

1. Execute only the numbered batch files using psql with -X -qAt -v ON_ERROR_STOP=1 -f and their private paths. Follow numerical order. Stop on any unexpected result. Each transaction checks the owner, vault, source and receipt and writes at most 200 occurrences and 1 MiB of complete SQL. Staging is hidden. Never run a wildcard that also executes publish or withdraw.
2. On a lost connection, query scripts/messages_receipts.sql with psql variables release and owner and save its single JSON row privately. Run the resume command below. Investigate any inconsistent receipt, and check an absent batch before replaying its original file. A changed batch or protected record stops replay.
3. Run the private verify.sql file against the database. Check seen = new + reused + held + excluded, expected batch count, the verified flag, and private citation samples against the preserved input. The local verify command checks file integrity only. Check scripts/messages_held.sql with the same operator variables for the ordered held positions, reasons and scope digest.
4. A conflict blocks publication. Compare against the original evidence. To omit the exact reviewed held set, invoke private.exclude_message_holds_v1 with the owner, stream, release, plan digest and reviewed scope digest in an authorized transaction. This action excludes every held item in that list. It cannot change the wording of earlier messages. Save the review decision and repeat database verification. Otherwise leave the batch hidden for investigation. Withdrawing a snapshot prevents reactivation by replay.
5. Only after separate authorization run publish.sql once. Publication rechecks stored batch digests, disposition counts and visible parents, then updates the release and source revision in a single transaction. Reverify verified=true and state=published. Confirm direct authenticated readback and denied access cases before considering the import complete.
6. Enable PK_MESSAGES_ENABLED=true only in the intended Netlify Functions context and redeploy. Check the owner can see My messages, the published count, direct and group threads, date filters, missing bodies and source locators. Recheck logout, denied identities and isolation from ordinary search and AI. Capture UI and database receipts separately. A browser upload, automatic synchronization and external message AI are unavailable.

Private resume example after checking the database receipt follows.

    python3 scripts/messages_adapter.py resume "$PLAN" --report "$PRIVATE/report.json"

## Export, withdrawal and deletion

Use scripts/messages_export.sql with psql -X -qAt -v ON_ERROR_STOP=1 and the verified owner and stream variables. Write its JSON lines directly to a new 0600 private file. Check exit status, line count, external digest and source locators before releasing the export. The first-party export contains original decoded text, participants, roles, dates and attachment categories. Retain the versioned plan receipt alongside it. Attachment bytes and historical originals remain in the separate private backup.

For rollback, review dependent observations and execute the affected private withdraw.sql first. The release becomes unreadable and revision-bound cursors expire. Use source revocation when the entire stream must be unavailable. Disable the feature flag, redeploy the prior compatible code and recheck all reads. Existing staging and receipts remain private. A disabled interface alone cannot revoke direct owner reads.

Withdrawal preserves evidence. For separately authorized erasure, inventory decision references and linked observations, resolve dependencies, remove scoped occurrences, receipts, imports, passages and records, then empty releases and stream metadata in dependency order. Verify cascaded removal of derived search and participant rows. Account for operator files, backups, retention deadlines and any separately retained suppression markers before claiming deletion. The rollback test rehearses this only for a synthetic stream.
