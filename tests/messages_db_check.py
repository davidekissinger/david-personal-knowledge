"""Disposable, empty local Supabase-compatible database only. Always rolls back."""
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from uuid import UUID

import psycopg
from test_messages_adapter import adapter, events, prepare_example, FIX
from test_messages_contract import RESPONSES, schema

A = UUID('11111111-1111-4111-8111-111111111111')
B = UUID('22222222-2222-4222-8222-222222222222')
ORACLE = json.loads((FIX / "expected.json").read_text())


def checked(c, tmp):
    def one(sql, args=()):
        return c.execute(sql, args).fetchone()[0]

    def actor(uid=A):
        c.execute('reset role')
        c.execute("select set_config('request.jwt.claims',%s,true)", (json.dumps({'sub': str(uid)}),))
        c.execute("set local role authenticated")

    def counts():
        return tuple(one("select count(*) from public." + t) for t in
                     ('records', 'message_index', 'passages', 'message_participants', 'message_releases'))

    def denied():
        assert counts() == (0, 0, 0, 0, 0)
        assert one('select public.message_coverage_v1()') == []
        assert not one("select has_function_privilege('authenticated','private.message_guard(uuid,uuid)','execute')")

    def rpc(payload):
        name = dict(search="search_messages", read="read_message", context="message_context")[payload["action"]]
        value = one(f"select public.{name}_v1(%s::jsonb)", (json.dumps(payload),))
        if "status" not in value:
            schema(RESPONSES).validate(value)
        return value

    def fails(cmd):
        try:
            with c.transaction():
                cmd()
        except psycopg.Error:
            return
        raise AssertionError("Unexpected success")

    def run(f):
        sql = f.read_text()
        assert sql.startswith('begin;\n') and sql.endswith('commit;\n')
        with c.transaction():
            cur = c.execute(sql[7:-8])
            while cur.description is None and cur.nextset():
                pass
            return cur.fetchone()[0]

    def prepared(name):
        bundle, _ = prepare_example(tmp, name)
        review = dict(manifest=adapter.file_sha(bundle/'manifest.json'), approved=True, exclude=[])
        result = adapter.plan(bundle, A, review, 4)
        assert adapter.plan(bundle, A, review, 4) == result
        return result, events(bundle)

    assert one("select count(*) from public.sources") == 0
    assert one("select owner_id from private.app_control") is None
    for who in (A, B):
        c.execute("insert into auth.users(id,email,email_confirmed_at) values(%s,%s,now())",
                  (who, f"{who}@example.invalid"))
        c.execute("insert into public.vaults(owner_id) values(%s)", (who,))
    c.execute("insert into public.vault_memberships(vault_id,user_id) select id,owner_id from public.vaults")
    c.execute("update private.app_control set owner_id=%s", (A,))
    base, rows = prepared("base")
    ids = {r["id"]: r["ordinal"] for r in rows}
    batches = sorted(base.glob("batch-*"))
    receipt = adapter.verify(base)
    c.execute("update private.app_control set owner_id=%s", (B,))
    fails(lambda: run(batches[0]))
    c.execute("update private.app_control set owner_id=%s", (A,))
    assert run(batches[0]) == 'committed'
    assert run(batches[0]) == 'already committed'
    assert run(base/'verify.sql')['verified'] is False
    fails(lambda: run(base/'publish.sql'))
    actor()
    denied()
    assert one("select count(*) from public.sources") == 0
    c.execute('reset role')
    done = one("select jsonb_agg(payload_digest order by batch) from private.message_batches")
    assert adapter.resume(base, dict(**receipt, committed=done))["remaining"] == 2
    for batch in batches[1:]:
        run(batch)
    assert run(base/'verify.sql')['new'] == 12
    assert run(base/'publish.sql')['verified']
    for batch in batches:
        assert run(batch) == 'already committed'
    actor()
    assert counts()[:3] == (12, 12, 11)
    assert one('select count(*) from public.import_runs') == 0
    for table in ('message_releases','message_index','message_participants'):
        assert not one("select has_table_privilege('authenticated',%s,'INSERT,UPDATE,DELETE')", (table,))
        assert not one("select has_table_privilege('anon',%s,'SELECT')", (table,))
    for fn in ('search_passages','search_passages_recent'):
        assert not one(f"select count(*) from public.{fn}('garden',20,true)")
    for check in ORACLE["baseChecks"]:
        out = rpc(check["input"])
        got = [ids[i['id']] for i in out["items"]]
        if "ordinals" in check:
            assert got == check["ordinals"], got
        else:
            assert sorted(got) == check["ordinalsUnordered"]
    if os.getenv('MY_MESSAGES_BROWSER') == '1':
        from messages_browser import browser_checks
        browser_checks(rpc, one("select public.message_coverage_v1()"))
    rev = out["revision"]
    for row in rows:
        detail = rpc(dict(action="read", id=row["id"], revision=rev))
        assert detail["body"] == row["body"]
        assert detail["locator"] == row["locator"]
        assert sum(x['end']-x['start'] for x in detail['citations']) == len(row["body"] or '')
        ctx = rpc(dict(action='context', id=row["id"], revision=rev))
        assert {x['id'] for x in ctx['items']} == {r["id"] for r in rows if r["thread"] == row["thread"]}
    for order in ('oldest','newest'):
        query = dict(action='search', channel='mms', limit=1, order=order)
        results = []
        for i in range(6):
            page = rpc(query)
            results += [x["id"] for x in page["items"]]
            if not page["next"]:
                break
            assert rpc(dict(query, channel="sms", after=page["next"]))["status"] == 409
            query["after"] = page["next"]
        assert len(set(results)) == len(results) == 5
    for q in ({'owner':'test'}, {'limit':0}, {'timeZone':'Invalid/invalid'}, {'query':'?!'},
              {'from':'2026-02-30'}, {'from':'2026-02-01','to':'2026-01-01'}):
        assert rpc(dict(action="search", channel='sms', **q))["status"] == 400
    actor(B)
    denied()
    for change in ("update public.vault_memberships set revoked_at=now()", "update public.vaults set status='suspended'",
                   "update public.sources set sync_status='revoked'", "update auth.users set email_confirmed_at=null",
                   "update private.app_control set owner_id=null", "update public.sources set access_scope='shared'"):
        with c.transaction(force_rollback=True):
            c.execute("reset role")
            c.execute(change)
            actor()
            denied()
            assert rpc(dict(action='read', id=rows[0]['id'], revision=rev))['status'] in (403, 404, 409)
    c.execute('reset role')
    export = (FIX.parents[2] / 'scripts/messages_export.sql').read_text()
    export = export[export.index('with binding'):export.rindex('commit;')].replace(":'owner'", "'"+str(A)+"'").replace(":'stream'", "'"+receipt['stream']+"'")
    exported = [record[0] for record in c.execute(export)]
    assert len(exported) == 12
    assert {r['id']:r['body'] for r in exported} == {r['id']:r['body'] for r in rows}
    fails(lambda: c.execute("update public.message_participants set owner_id=%s",(B,)))
    fails(lambda: c.execute("update public.records set message_release_id=null,record_type='note'"))
    other, _ = prepared('overlap')
    with c.transaction(force_rollback=True):
        c.execute("update public.records set record_status='deleted' where id=%s", (rows[1]['id'],))
        for f in sorted(other.glob("batch-*")):
            run(f)
        assert run(other/'verify.sql')['held'] == 1
        fails(lambda: run(other/'publish.sql'))
    for f in sorted(other.glob("batch-*")):
        run(f)
    status = run(other / "verify.sql")
    assert (status["new"], status["reused"]) == (1, 4)
    run(other / "publish.sql")
    actor()
    assert counts()[0] == 13
    assert rpc(dict(action='read', id=rows[0]['id'], revision=rev))['status'] == 409
    c.execute('reset role')
    conflict, _ = prepared("conflict")
    run(next(conflict.glob('batch-*')))
    assert run(conflict/'verify.sql')['held'] == 1
    fails(lambda: run(conflict/'publish.sql'))
    # Exact reviewed omission scope is mandatory, even for a single hold.
    with c.transaction(force_rollback=True):
        r = adapter.verify(conflict)
        args = (A, r['stream'], r['release'], r['plan'])
        sql = "select private.exclude_message_holds_v1(%s,%s,%s,%s,%s)"
        fails(lambda: one(sql, (*args,'wrong')))
        approval = adapter.sha(b"1:1:conflicting_identity")
        assert one(sql, (*args, approval)) == 1
        assert run(conflict/'verify.sql')['excluded'] == 1
    run(conflict/'withdraw.sql')
    run(other/'withdraw.sql')
    actor()
    assert counts()[0] == 12
    c.execute("reset role")
    run(base/'withdraw.sql')
    fails(lambda: run(batches[0]))
    actor()
    denied()
    c.execute("reset role")
    # Rehearse dependency order on this synthetic source only. No live purge tool.
    c.execute("delete from private.message_occurrences; delete from private.message_batches;"
              "delete from private.message_jobs; delete from public.import_runs; delete from public.passages;"
              "delete from public.records; delete from public.message_releases; delete from private.message_streams;"
              "delete from public.sources")
    assert counts() == (0, 0, 0, 0, 0)


if __name__ == '__main__':
    if not __debug__ or os.getenv('PGHOST') not in ('localhost', '127.0.0.1') or os.getenv('PGDATABASE') != 'messages_test':
        raise SystemExit('Requires an empty disposable local messages_test database with migrations applied.')
    with TemporaryDirectory() as folder, psycopg.connect() as db:
        if db.info.host not in ('localhost','127.0.0.1') or db.info.dbname != 'messages_test':
            raise SystemExit('Wrong database.')
        with db.transaction(force_rollback=True):
            checked(db, Path(folder))
    print('Message staging, reconciliation, nine searches, reads, context, isolation and rollback checks passed.')
