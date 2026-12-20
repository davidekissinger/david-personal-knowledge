-- Operator-only workflow. Empty schema changes only. No application write grants.
begin;
set local lock_timeout = '4s';
create function private.message_guard(who uuid, stream_key uuid) returns uuid
language plpgsql security invoker set search_path='' as $$
declare v uuid;
begin
 perform pg_advisory_xact_lock(hashtextextended(who::text||stream_key::text,0));
 select m.vault_id into v from private.app_control c
 join auth.users u on c.owner_id=u.id
 join public.vault_memberships m on m.user_id=u.id
 join public.vaults vlt on vlt.id=m.vault_id and vlt.owner_id=u.id
 where c.singleton and u.id=who and u.email_confirmed_at is not null
   and m.revoked_at is null and m.role='owner' and vlt.status='active'
 for share of c,u,m,vlt;
 if not found then raise exception 'Owner binding unavailable'; end if;
 return v;
end $$;

-- Compare stored content and relationships to the receipt on resume and verify.
create function private.message_batch_digest(rel uuid,num int) returns text
language sql stable security invoker set search_path='' set timezone='UTC' as $$
 select encode(sha256(convert_to(string_agg(encode(sha256(convert_to(jsonb_build_array(
   to_jsonb(o),to_jsonb(r),to_jsonb(i),
   (select jsonb_agg(to_jsonb(p) order by p.ordinal) from public.passages p where p.record_id=o.record_id),
   (select jsonb_agg(to_jsonb(a) order by a.position) from public.message_participants a where a.record_id=o.record_id)
   )::text,'UTF8')),'hex'),'' order by o.part,o.ordinal),'UTF8')),'hex')
 from private.message_occurrences o left join public.records r on r.id=o.record_id
 left join public.message_index i on i.record_id=o.record_id
 where o.release_id=rel and o.batch=num
$$;

create function private.stage_messages_v1(who uuid, stream_key uuid, rel uuid, snap text, rules_hash text,
  plan_hash text, total int, batches int, num int, batch_hash text, payload text) returns text
language plpgsql security invoker set search_path='' as $$
declare
 v uuid := private.message_guard(who,stream_key);
 sid uuid; gen bigint; run uuid := gen_random_uuid(); receipt private.message_batches;
 jobs private.message_jobs; state_now text; items jsonb; item jsonb; prior private.message_occurrences;
 rec uuid; decision text; problem text; at_time timestamptz; body text;
 added int := 0; non_imported int := 0; held int := 0; earlier_snapshot boolean; pos int; part_text text;
begin
 if batch_hash is distinct from encode(sha256(convert_to(payload,'UTF8')),'hex')
    or num not between 1 and batches or octet_length(payload)>524288 or batches>total then
    raise exception 'Batch mismatch'; end if;
 items := payload::jsonb;
 if jsonb_typeof(items)<>'array' or jsonb_array_length(items) not between 1 and 200 then
   raise exception 'Invalid batch'; end if;
 insert into public.sources(owner_id,vault_id,source_type,source_name,external_id,metadata)
 values(who,v,'upload','My messages','messages-v1/'||stream_key,
   jsonb_build_object('importer','messages-v1','revision',gen_random_uuid()))
 on conflict(owner_id,source_type,external_id) do nothing;
 select id into sid from public.sources where owner_id=who and vault_id=v and source_type='upload'
  and external_id='messages-v1/'||stream_key and sync_status in ('pending','complete','partial')
  and access_scope='private' and metadata->>'importer'='messages-v1' for update;
 if not found then raise exception 'Private source unavailable'; end if;
 insert into private.message_streams(source_id,vault_id,owner_id,stream,rules)
 values(sid,v,who,stream_key,rules_hash) on conflict(source_id) do nothing;
 select generation+1 into gen from private.message_streams where source_id=sid and stream=stream_key
   and rules=rules_hash and owner_id=who and vault_id=v for update;
 if not found then raise exception 'Stream configuration changed'; end if;
 select * into jobs from private.message_jobs where release_id=rel;
 if not found then
   if num<>1 then raise exception 'Missing first batch'; end if;
   insert into public.message_releases(id,source_id,owner_id,vault_id,generation) values(rel,sid,who,v,gen);
   insert into private.message_jobs(release_id,source_id,vault_id,owner_id,snapshot,plan,expected,batch_count)
     values(rel,sid,v,who,snap,plan_hash,total,batches);
   update private.message_streams set generation=gen where source_id=sid;
 elsif (jobs.source_id,jobs.snapshot,jobs.plan,jobs.expected,jobs.batch_count)
    is distinct from (sid,snap,plan_hash,total,batches) then raise exception 'Changed batch plan';
 end if;
 select state into state_now from public.message_releases where id=rel for update;
 if state_now='withdrawn' then raise exception 'Release withdrawn'; end if;
 select * into receipt from private.message_batches where release_id=rel and batch=num;
 if found then
   if receipt.payload_digest is distinct from batch_hash or
       receipt.stored_digest is distinct from private.message_batch_digest(rel,num) then
     raise exception 'Receipt mismatch'; end if;
   return 'already committed';
 end if;
 if state_now<>'staging' or num>1 and not exists(
   select 1 from private.message_batches where release_id=rel and batch=num-1) then
   raise exception 'Batch order mismatch'; end if;
 -- A first snapshot can contain indistinguishable legitimate sends. Preserve
 -- all of them without probing the growing set of this snapshot's own rows.
 earlier_snapshot := exists(select 1 from public.message_releases where source_id=sid and id<>rel);
 for item in select value from jsonb_array_elements(items) loop
   rec := null; problem := null; prior := null;
   if item?'reason' then
     if item-array['part','ordinal','reason']<>'{}' or item->>'reason' !~ '^[a-z_]{1,40}$' then
       raise exception 'Invalid exclusion'; end if;
     problem := item->>'reason';
     decision := case when problem='excluded' then 'excluded' else 'held' end;
   else
     if item->>'provider' is not null then
       select * into prior from private.message_occurrences where source_id=sid and disposition='new'
        and provider=item->>'provider';
       if found and prior.evidence is distinct from decode(item->>'evidence','hex') then problem := 'conflicting_identity';
       elsif not found and exists (select 1 from private.message_occurrences where source_id=sid
        and disposition='new' and evidence=decode(item->>'evidence','hex') and provider is null) then problem:='changed_identity';
       end if;
     elsif earlier_snapshot then
       select * into prior from private.message_occurrences where source_id=sid and disposition='new'
         and release_id<>rel and evidence=decode(item->>'evidence','hex') limit 1;
       if found then
         if prior.provider is not null or (item->>'repeat')::boolean or item->>'body' is null
           or exists(select 1 from private.message_occurrences where source_id=sid and disposition='new'
              and release_id<>rel and evidence=decode(item->>'evidence','hex') and record_id<>prior.record_id) then
          problem := 'ambiguous_replay'; end if;
       elsif exists(select 1 from private.message_occurrences where source_id=sid and disposition='new'
           and release_id<>rel and slot=decode(item->>'slot','hex')) then problem := 'changed_evidence';
       end if;
     end if;
     if prior.record_id is not null and not exists (
       select 1 from public.records r join public.message_releases l on l.id=r.message_release_id
       where r.id=prior.record_id and r.owner_id=who and r.source_id=sid and r.vault_id=v
       and l.state='published' and r.record_status='active' and r.content_hash=item->>'evidence') then
       problem := coalesce(problem,'protected_record'); end if;
     if problem is not null then decision := 'held';
     elsif prior.record_id is not null then decision := 'reused'; rec := prior.record_id;
     else
       decision := 'new'; rec := (item->>'id')::uuid;
       at_time := to_timestamp((item->>'ms')::bigint / 1000.0);
       body := item->>'body';
       if octet_length(body)>65536 or jsonb_array_length(item->'parties') not between 1 and 200
          or octet_length(item::text)>300000 or length(item->>'evidence')<>64 then
         raise exception 'Event outside profile'; end if;
       insert into public.records(id,owner_id,vault_id,source_id,external_id,record_type,title,occurred_at,
               version_label,content_hash,message_release_id,metadata)
       values(rec,who,v,sid,rec::text,'phone_message','Phone message',at_time,'messages-v1',
          item->>'evidence',rel,case when item->'counts'='{}'::jsonb then '{}'::jsonb
          else jsonb_build_object('attachmentCounts',item->'counts') end);
       insert into public.message_index(record_id,source_id,vault_id,owner_id,release_id,occurred_at,
         thread_id,thread_quality,channel,direction,label,subject,locator,attachment_kinds,body_state,normalized_body)
       values(rec,sid,v,who,rel,at_time,(item->>'thread')::uuid,item->>'quality',item->>'channel',
         item->>'direction',item->>'label',item->>'subject',item->>'locator',
         array(select jsonb_array_elements_text(item->'kinds')),
         case when body is null then 'no_plain_text' else 'text' end,private.message_fold(body));
       insert into public.message_participants(record_id,vault_id,owner_id,position,role,address_kind,
         address_normalized,source_address,label,is_self,provenance)
        select rec,v,who,n,x->>'role',x->>'kind',x->>'normalized',x->>'address',x->>'label',
         (x->>'isSelf')::boolean,x->>'basis' from jsonb_array_elements(item->'parties') with ordinality t(x,n);
       for pos in 0..coalesce((length(body)-1)/2400,-1) loop
         part_text := substring(body from pos*2400+1 for 2400);
         insert into public.passages(record_id,vault_id,owner_id,ordinal,content,citation_locator)
          values(rec,v,who,pos,part_text,(item->>'locator')||' · ['||pos*2400||','||(pos*2400+length(part_text))||')');
       end loop;
       if body is distinct from (select string_agg(content,'' order by ordinal) from public.passages where record_id=rec)
         or jsonb_array_length(item->'parties')<>(select count(*) from public.message_participants where record_id=rec)
         then raise exception 'Content check failed'; end if;
       added := added + 1;
     end if;
   end if;
   if decision='held' then held := held+1; end if;
   if decision in ('held','excluded') then non_imported:=non_imported+1; end if;
   insert into private.message_occurrences(release_id,source_id,batch,part,ordinal,
       evidence,provider,slot,record_id,disposition,reason)
    values(rel,sid,num,(item->>'part')::int,(item->>'ordinal')::int,
      decode(item->>'evidence','hex'),item->>'provider',decode(item->>'slot','hex'),rec,decision,problem);
 end loop;
 insert into public.import_runs(id,source_id,owner_id,vault_id,completed_at,status,records_seen,records_imported,records_failed)
 values(run,sid,who,v,now(),case when non_imported>0 then 'partial' else 'complete' end,jsonb_array_length(items),added,held);
 insert into private.message_batches(release_id,batch,run_id,payload_digest,stored_digest,seen)
 values(rel,num,run,batch_hash,private.message_batch_digest(rel,num),jsonb_array_length(items));
 return 'committed';
end $$;

create function private.finish_messages_v1(who uuid,stream_key uuid,rel uuid,plan_hash text,op text)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare
 v uuid := private.message_guard(who,stream_key); j private.message_jobs; state_now text;
 present int; computed text; totals jsonb; n int; missing int; num_new int; excluded int;
begin
 if op not in ('verify','publish','withdraw') then raise exception 'Invalid operation'; end if;
 select job.* into j from private.message_jobs job join private.message_streams st using(source_id)
 join public.sources s on s.id=job.source_id
 where job.release_id=rel and job.owner_id=who and job.vault_id=v and job.plan=plan_hash
   and st.stream=stream_key and s.external_id='messages-v1/'||stream_key and s.access_scope='private'
   and s.metadata->>'importer'='messages-v1' and s.sync_status<>'revoked' for update of job,s;
 if not found then raise exception 'Release unavailable'; end if;
 select state into state_now from public.message_releases where id=rel for update;
 if state_now='withdrawn' then raise exception 'Release withdrawn'; end if;
 if op='withdraw' then
   update public.message_releases set state='withdrawn',withdrawn_at=now() where id=rel;
   update public.sources set sync_status=case when exists(
    select 1 from public.message_releases where source_id=j.source_id and state='published')
    then 'partial' else 'pending' end where id=j.source_id;
   return '{"state":"withdrawn"}';
 end if;
 select count(*),encode(sha256(convert_to(string_agg(payload_digest,'' order by batch),'UTF8')),'hex')
  into present,computed from private.message_batches where release_id=rel;
 select count(*),count(*) filter(where disposition='held'),count(*) filter(where disposition='new'),
    count(*) filter(where disposition='excluded') into n,missing,num_new,excluded
 from private.message_occurrences where release_id=rel;
 totals := jsonb_build_object('state',state_now,'seen',n,'held',missing,'excluded',excluded,
   'new',num_new,'reused',n-missing-num_new-excluded,'batches',present,'expectedBatches',j.batch_count);
 if present<>j.batch_count or n<>j.expected or missing>0 then
   if op='publish' then raise exception 'Release incomplete or held'; end if;
   return totals||'{"verified":false}'::jsonb;
 end if;
 if computed is distinct from plan_hash or num_new<>(select count(*) from public.records where message_release_id=rel)
    or num_new<>(select count(*) from public.message_index where release_id=rel)
    or exists(select 1 from private.message_batches b where b.release_id=rel and
         b.stored_digest is distinct from private.message_batch_digest(rel,b.batch))
    or exists(select 1 from private.message_occurrences o join public.records r on r.id=o.record_id
       join public.message_releases l on l.id=r.message_release_id where o.release_id=rel
       and (r.record_status<>'active' or (o.disposition='reused' and l.state<>'published'))) then
   raise exception 'Publication evidence mismatch'; end if;
 if op='verify' then
   update private.message_jobs set verified_at=now() where release_id=rel;
 elsif state_now='staging' then
   if j.verified_at is null then raise exception 'Verify before publication'; end if;
   update public.message_releases set state='published',published_at=now() where id=rel;
   update public.sources set sync_status=case when excluded>0 or sync_status='partial' then 'partial' else 'complete' end,
     updated_at=now(),last_synced_at=now() where id=j.source_id;
   totals := totals||'{"state":"published"}'::jsonb;
 end if;
 return totals||'{"verified":true}'::jsonb;
end $$;
revoke all on function private.message_guard(uuid,uuid),private.message_batch_digest(uuid,int),
 private.stage_messages_v1(uuid,uuid,uuid,text,text,text,int,int,int,text,text),
 private.finish_messages_v1(uuid,uuid,uuid,text,text) from public,anon,authenticated;
-- An operator must review the exact held locations and approve the resulting
-- omission list. Retain only reason codes and locators for excluded events.
create function private.exclude_message_holds_v1(who uuid,stream_key uuid,rel uuid,plan_hash text,
 approved text) returns int language plpgsql security invoker set search_path='' as $$
declare v uuid:=private.message_guard(who,stream_key); job private.message_jobs;
 actual text; num int; changed int;
begin
 select j.* into job from private.message_jobs j join private.message_streams st using(source_id)
 join public.message_releases l on l.id=j.release_id join public.sources s on s.id=j.source_id
 where j.release_id=rel and j.vault_id=v and j.owner_id=who and j.plan=plan_hash and st.stream=stream_key
  and s.sync_status<>'revoked' and s.access_scope='private' and s.metadata->>'importer'='messages-v1'
  and s.external_id='messages-v1/'||stream_key and l.state='staging' for update of j,l,s;
 if not found or job.batch_count<>(select count(*) from private.message_batches where release_id=rel) then
   raise exception 'Release unavailable or incomplete'; end if;
 select encode(sha256(convert_to(string_agg(part||':'||ordinal||':'||reason,',' order by part,ordinal),'UTF8')),'hex')
 into actual from private.message_occurrences where release_id=rel and disposition='held';
 if actual is null or actual is distinct from approved then raise exception 'Review held list first'; end if;
 changed := 0;
 for num in select distinct batch from private.message_occurrences where release_id=rel and disposition='held' loop
   if (select stored_digest from private.message_batches where release_id=rel and batch=num)
     is distinct from private.message_batch_digest(rel,num) then raise exception 'Receipt mismatch'; end if;
   with excluded as (
     update private.message_occurrences set disposition='excluded',evidence=null,provider=null,slot=null
       where release_id=rel and batch=num and disposition='held' returning 1
   ) select changed+count(*) into changed from excluded;
   update private.message_batches set stored_digest=private.message_batch_digest(rel,num)
     where release_id=rel and batch=num;
 end loop;
 update private.message_jobs set verified_at=null where release_id=rel;
 return changed;
end $$;
revoke all on function private.exclude_message_holds_v1(uuid,uuid,uuid,text,text) from public,anon,authenticated;
commit;
