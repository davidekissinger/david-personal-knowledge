-- Operator only. Bind owner and stream with psql -v, redirect stdout to a private file.
-- Each JSON line is one published message. No attachment data or operator diagnostics.
begin;
set local statement_timeout='300s';
set local lock_timeout='5s';
with binding as materialized (
 select private.message_guard(:'owner'::uuid,:'stream'::uuid) as v
), eligible as materialized (
 select m.* from binding b join public.message_index m on m.vault_id=b.v
 join public.sources s on s.id=m.source_id
 join public.message_releases l on m.release_id=l.id
 join public.records r on m.record_id=r.id
 where s.owner_id=:'owner'::uuid and s.access_scope='private' and s.external_id='messages-v1/'||:'stream'
 and s.metadata->>'importer'='messages-v1' and s.sync_status in ('partial','complete')
 and l.state='published' and r.record_status in ('active','closed')
)
select jsonb_build_object('version','messages-v1','id',m.record_id,'date',m.occurred_at,
 'channel',m.channel,'direction',m.direction,'label',m.label,'subject',m.subject,'locator',m.locator,
 'thread',m.thread_id,'threadQuality',m.thread_quality,'omitted',m.attachment_kinds,
 'body',(select string_agg(content,'' order by ordinal) from public.passages where record_id=m.record_id),
 'participants',(select jsonb_agg(jsonb_build_object('role',role,'address',source_address,'label',label,
    'self',is_self,'basis',provenance) order by position) from public.message_participants where record_id=m.record_id))
from eligible m order by m.occurred_at,m.record_id;
commit;
