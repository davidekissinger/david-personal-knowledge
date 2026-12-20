-- Additive, owner-only correspondence. No data or credentials in migrations.
begin;
set local lock_timeout = '4s';

-- Only this zero-argument predicate needs to read auth.users. Do not grant
-- the application's invoker functions or authenticated role access to Auth.
create function private.message_owner_confirmed() returns boolean
language sql stable security definer set search_path = '' as $$
 select private.is_app_owner() and exists (
   select 1 from auth.users where id = auth.uid() and email_confirmed_at is not null
 );
$$;
revoke all on function private.message_owner_confirmed() from public, anon, authenticated;
grant execute on function private.message_owner_confirmed() to authenticated;

create function private.message_fold(t text) returns text
language sql immutable strict parallel safe security invoker set search_path = '' as $$
 select btrim(regexp_replace(lower(pg_catalog.normalize(t,'NFC')), '[[:space:]]+', ' ', 'g'))
$$;
revoke all on function private.message_fold(text) from public,anon,authenticated;
grant execute on function private.message_fold(text) to authenticated;

create table public.message_releases (
 id uuid primary key, source_id uuid not null, vault_id uuid not null, owner_id uuid not null,
 generation bigint not null check(generation>0),
 state text not null default 'staging' check(state in ('staging','published','withdrawn')),
 published_at timestamptz, withdrawn_at timestamptz,
 check ((state='staging') = (published_at is null) or state='withdrawn'),
 check ((state='withdrawn') = (withdrawn_at is not null)),
 unique(source_id,generation), unique(id,source_id,vault_id,owner_id),
 foreign key(source_id,vault_id,owner_id) references public.sources(id,vault_id,owner_id)
);
create unique index messages_single_staging on public.message_releases(source_id) where state='staging';
alter table public.records add column message_release_id uuid,
 add constraint records_phone_kind check ((record_type='phone_message')=(message_release_id is not null)),
 add constraint records_phone_release foreign key(message_release_id,source_id,vault_id,owner_id)
  references public.message_releases(id,source_id,vault_id,owner_id),
 add constraint records_phone_identity unique(id,source_id,vault_id,owner_id,occurred_at,message_release_id);
create index records_phone_release_idx on public.records(message_release_id) where message_release_id is not null;

create table public.message_index (
 record_id uuid primary key, source_id uuid not null, vault_id uuid not null, owner_id uuid not null,
 release_id uuid not null, occurred_at timestamptz not null,
 thread_id uuid not null, thread_quality text not null check(thread_quality in ('resolved','isolated')),
 channel text not null check(channel in ('sms','mms')),
 direction text not null check(direction in ('received','sent')),
 label text not null check(length(label)<=160), subject text check(length(subject)<=1000),
 locator text not null check(length(locator)<=360),
 attachment_kinds text[] not null check(attachment_kinds <@ array['image','video','audio','calendar','contact','other'] and cardinality(attachment_kinds)<=6),
 has_attachment boolean generated always as (cardinality(attachment_kinds)>0) stored,
 body_state text not null check(body_state in ('text','no_plain_text')),
 normalized_body text check(octet_length(normalized_body)<=196608),
 search_vector tsvector generated always as (strip(to_tsvector('simple'::regconfig,normalized_body))) stored,
 check ((body_state='text')=(normalized_body is not null)),
 unique(record_id,vault_id,owner_id),
 foreign key(record_id,source_id,vault_id,owner_id,occurred_at,release_id)
  references public.records(id,source_id,vault_id,owner_id,occurred_at,message_release_id) on delete cascade
);
create index message_terms on public.message_index using gin(search_vector);
create index message_time on public.message_index(vault_id,owner_id,occurred_at desc,record_id desc);
create index message_thread on public.message_index(vault_id,owner_id,thread_id,occurred_at,record_id);
create index message_release_entries on public.message_index(release_id);
create table public.message_participants (
 record_id uuid not null, vault_id uuid not null, owner_id uuid not null,
 position smallint not null check(position between 1 and 200),
 role text not null check(role in ('from','to','cc','bcc','unknown')),
 address_kind text not null check(address_kind in ('phone','short','email','opaque','sender','unknown')),
 address_normalized text not null check(length(address_normalized)<=320),
 source_address text check(length(source_address)<=320), label text check(length(label)<=200),
 label_normalized text generated always as (private.message_fold(label)) stored,
 is_self boolean not null, provenance text not null check(provenance in ('explicit','self_alias','placeholder','fallback','unresolved')),
 primary key(record_id,position),
 foreign key(record_id,vault_id,owner_id) references public.message_index(record_id,vault_id,owner_id) on delete cascade
);
create index message_address on public.message_participants(vault_id,owner_id,address_normalized,record_id);

-- Operator metadata has no client policies or grants.
create table private.message_streams (
 source_id uuid primary key, vault_id uuid not null, owner_id uuid not null,
 stream uuid not null, rules text not null, generation bigint not null default 0,
 unique(vault_id,stream),
 foreign key(source_id,vault_id,owner_id) references public.sources(id,vault_id,owner_id)
);
create table private.message_jobs (
 release_id uuid primary key, source_id uuid not null references private.message_streams,
 vault_id uuid not null, owner_id uuid not null, snapshot text not null, plan text not null,
 expected integer not null check(expected between 1 and 250000), batch_count integer not null check(batch_count>0),
 verified_at timestamptz, unique(source_id,snapshot), unique(release_id,source_id),
 foreign key(release_id,source_id,vault_id,owner_id) references public.message_releases(id,source_id,vault_id,owner_id)
);
create table private.message_batches (
 release_id uuid not null references private.message_jobs, batch integer not null check(batch>0),
 run_id uuid unique not null references public.import_runs, payload_digest text not null,
 stored_digest text not null, seen integer not null check(seen between 1 and 200),
 primary key(release_id,batch)
);
create table private.message_occurrences (
 release_id uuid not null, source_id uuid not null, batch integer not null,
 part integer not null check(part>0), ordinal integer not null check(ordinal>0),
 evidence bytea, provider text, slot bytea, record_id uuid references public.records,
 disposition text not null check(disposition in ('new','reused','excluded','held')),
 reason text, primary key(release_id,part,ordinal),
 check ((disposition in ('new','reused'))=(record_id is not null)),
 foreign key(release_id,source_id) references private.message_jobs(release_id,source_id),
 foreign key(release_id,batch) references private.message_batches deferrable initially deferred
);
create index message_batch_entries on private.message_occurrences(release_id,batch);
create index message_record_observations on private.message_occurrences(record_id);
create unique index message_unambiguous_link on private.message_occurrences(release_id,record_id)
 where record_id is not null;
create unique index message_provider on private.message_occurrences(source_id,provider)
 where disposition='new' and provider is not null;
-- A hash index is a candidate lookup. Compare the complete digest and
-- the stream on every match. Private hashes retain all 32 bytes.
create index message_fingerprint on private.message_occurrences using hash(evidence) where disposition='new';
create index message_slot on private.message_occurrences using hash(slot) where disposition='new';

do $$
declare t regclass;
begin
 foreach t in array array['private.message_streams'::regclass,'private.message_batches'::regclass,
   'private.message_occurrences'::regclass,'private.message_jobs'::regclass,
   'public.message_index'::regclass,'public.message_participants'::regclass,'public.message_releases'::regclass] loop
   execute format('alter table %s enable row level security',t);
   execute format('revoke all on %s from public,anon,authenticated',t);
 end loop;
end $$;
grant select on public.message_index,public.message_participants,public.message_releases to authenticated;

-- Acyclic visibility chain: membership -> source -> release -> record -> children.
create policy message_source_visible on public.sources as restrictive for select to authenticated
 using (metadata->>'importer' is distinct from 'messages-v1' or
   ((select private.message_owner_confirmed()) and access_scope='private' and sync_status in ('complete','partial')));
create policy messages_hide_runs on public.import_runs as restrictive for select to authenticated
 using (source_id is null or source_id in (
  select id from public.sources where metadata->>'importer' is distinct from 'messages-v1'));
create policy published_messages on public.message_releases for select to authenticated
 using (owner_id=(select auth.uid()) and state='published' and (select private.message_owner_confirmed())
   and source_id in (select id from public.sources where source_type='upload' and access_scope='private'
     and metadata->>'importer'='messages-v1' and sync_status in ('complete','partial')));
create policy record_publication on public.records as restrictive for select to authenticated
 using (message_release_id is null or (record_status in ('active','closed')
   and message_release_id in (select id from public.message_releases)));
-- Keep parent checks keyed by record, including direct reads. OFFSET 0
-- avoids rebuilding a hash of the entire visible vault on each detail lookup.
create policy message_read on public.message_index for select to authenticated using (owner_id=(select auth.uid()) and exists (
 select 1 from public.records r where r.id=message_index.record_id and r.message_release_id is not null offset 0));
create policy participant_read on public.message_participants for select to authenticated using (owner_id=(select auth.uid()) and exists (
 select 1 from public.records r where r.id=message_participants.record_id and r.message_release_id is not null offset 0));
alter policy passages_record_visible on public.passages using (exists (
 select 1 from public.records r where r.id=passages.record_id and r.owner_id=passages.owner_id offset 0));

create function private.guard_message_binding() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if tg_table_name='records' then
   if new.message_release_id is null and old.message_release_id is null then return new; end if;
   if (to_jsonb(old)-'record_status') is distinct from (to_jsonb(new)-'record_status') then
     raise exception 'Immutable message evidence' using errcode='23514';
   end if;
   if old.record_status<>new.record_status then
     update public.sources set metadata=metadata||jsonb_build_object('revision',gen_random_uuid()) where id=old.source_id;
   end if;
 elsif tg_table_name='message_releases' then
   if (new.id,new.source_id,new.vault_id,new.owner_id,new.generation) is distinct from
      (old.id,old.source_id,old.vault_id,old.owner_id,old.generation)
     or old.state='withdrawn' or new.state='staging' or old.state=new.state then
     raise exception 'Invalid release change' using errcode='23514';
   end if;
   update public.sources set metadata=metadata||jsonb_build_object('revision',gen_random_uuid()) where id=old.source_id;
 else
   raise exception 'Immutable message binding' using errcode='23514';
 end if;
 return new;
end $$;
revoke all on function private.guard_message_binding() from public,anon,authenticated;
create trigger messages_binding before update on public.records for each row execute function private.guard_message_binding();
create trigger messages_binding before update on public.message_releases for each row execute function private.guard_message_binding();
create trigger messages_binding before update on public.message_index for each row execute function private.guard_message_binding();
create trigger messages_binding before update on public.message_participants for each row execute function private.guard_message_binding();

-- Compatibility for the existing generic read and AI paths.
create or replace function public.search_passages(search_query text, max_results integer default 20, include_history boolean default false)
returns table(passage_id uuid,record_id uuid,title text,author_name text,occurred_at timestamptz,record_status text,source_name text,source_uri text,citation_locator text,excerpt text,rank real)
language sql stable security invoker set search_path = '' as $$
  with q as (select websearch_to_tsquery('english',left(coalesce(search_query,''),500)) as query)
  select p.id,r.id,r.title,r.author_name,r.occurred_at,r.record_status,s.source_name,s.source_uri,p.citation_locator,left(p.content,1400),ts_rank_cd(p.search_vector,q.query)
  from public.passages p join public.records r on r.id=p.record_id and r.owner_id=p.owner_id
  join public.sources s on s.id=r.source_id and s.owner_id=r.owner_id cross join q
  where r.message_release_id is null and p.search_vector @@ q.query and s.sync_status <> 'revoked' and r.record_status <> 'deleted'
    and (coalesce(include_history,false) or r.record_status <> 'superseded')
  order by ts_rank_cd(p.search_vector,q.query) desc,r.occurred_at desc nulls last,p.id
  limit least(greatest(coalesce(max_results,20),1),50);
$$;
create or replace function public.search_passages_recent(
  search_query text, max_results integer default 20, include_history boolean default false
)
returns table(
  passage_id uuid, record_id uuid, title text, author_name text, occurred_at timestamptz,
  record_status text, source_name text, source_uri text, citation_locator text,
  excerpt text, rank real
)
language sql stable security invoker set search_path = '' as $$
  with q as (
    select websearch_to_tsquery('english',left(coalesce(search_query,''),500)) as query
  )
  select p.id,r.id,r.title,r.author_name,r.occurred_at,r.record_status,
    s.source_name,s.source_uri,p.citation_locator,left(p.content,1400),
    ts_rank_cd(p.search_vector,q.query)
  from public.passages p
  join public.records r on r.id=p.record_id and r.owner_id=p.owner_id
  join public.sources s on s.id=r.source_id and s.owner_id=r.owner_id
  cross join q
  where r.message_release_id is null and p.search_vector @@ q.query
    and s.sync_status <> 'revoked' and r.record_status <> 'deleted'
    and (coalesce(include_history,false) or r.record_status <> 'superseded')
  order by r.occurred_at desc nulls last,ts_rank_cd(p.search_vector,q.query) desc,p.id
  limit least(greatest(coalesce(max_results,20),1),50);
$$;
notify pgrst,'reload schema';
commit;
