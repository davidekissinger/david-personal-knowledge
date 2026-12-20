begin;
set local lock_timeout = '4s';
-- Stable invoker reads share one snapshot per request, including the revision.
create function private.message_revision() returns text
language sql stable security invoker set search_path='' as $$
 select encode(sha256(convert_to(coalesce(string_agg(id::text || ':' || (metadata->>'revision'),
      ',' order by id),''),'UTF8')),'hex')
 from public.sources where metadata->>'importer'='messages-v1'
$$;

create function private.message_hits(ids uuid[], needle text default null) returns jsonb
language sql stable security invoker set search_path='' as $$
 with bodies as materialized (
  select record_id,string_agg(content,'' order by ordinal) as body
  from public.passages where record_id=any(ids) group by record_id
 )
 select coalesce(jsonb_agg(jsonb_build_object(
   'id',m.record_id,'occurredAt',m.occurred_at,'channel',m.channel,'direction',m.direction,
   'label',m.label,'threadQuality',m.thread_quality,'bodyState',m.body_state,'hasAttachment',m.has_attachment,
   'preview',substring(b.body from greatest(1,strpos(m.normalized_body,needle)-80) for 240)
 ) order by array_position(ids,m.record_id)),'[]'::jsonb)
 from public.message_index m left join bodies b using(record_id)
 where m.record_id=any(ids)
$$;

create function public.search_messages_v1(arg jsonb) returns jsonb
language plpgsql stable security invoker set search_path='' set plan_cache_mode='force_custom_plan' as $$
declare
 v uuid := (public.my_vault()->>'id')::uuid;
 actor uuid := auth.uid();
 rev text := private.message_revision();
 term text := private.message_fold(arg->>'query');
 mode text := coalesce(arg->>'mode','words');
 words tsquery;
 zone text := coalesce(arg->>'timeZone','America/New_York');
 lo timestamptz; hi timestamptz;
 person jsonb := arg->'participant';
 val text := btrim(person->>'value');
 oldest boolean := coalesce(arg->>'order','newest')='oldest';
 n integer;
 cursor_id uuid;
 anchor timestamptz;
 ids uuid[];
 next_cursor jsonb;
begin
 if v is null or not private.message_owner_confirmed() then return '{"status":403}'; end if;
 n := coalesce((arg->>'limit')::integer,25);
 cursor_id := (arg#>>'{after,id}')::uuid;
 if jsonb_typeof(arg) is distinct from 'object' or octet_length(arg::text)>16384
  or arg->>'action' is distinct from 'search'
  or arg-array['action','query','mode','timeZone','from','to','participant','order','direction','channel','hasAttachment','limit','after'] <> '{}'
  or not arg ?| array['query','from','to','participant','direction','channel','hasAttachment']
  or exists(select 1 from jsonb_each(arg) e where jsonb_typeof(value)<>case key
   when 'participant' then 'object' when 'after' then 'object' when 'hasAttachment' then 'boolean'
   when 'limit' then 'number' else 'string' end)
  or n not between 1 and 50 or length(zone) not between 1 and 64
  or (term is null and arg?'mode') or length(term)=0 or length(arg->>'query')>500
  or mode not in ('words','phrase') or arg->>'order' not in ('oldest','newest')
  or arg->>'channel' not in ('sms','mms') or arg->>'direction' not in ('sent','received')
  or (person is not null and (person-array['by','value']<>'{}' or coalesce(person->>'by','') not in ('name','address')
    or jsonb_typeof(person->'value') is distinct from 'string' or length(val) not between 1 and 200))
  or (arg?'after' and (cursor_id is null or length(arg#>>'{after,id}')<>36 or (arg->'after')-array['id','revision']<>'{}'
      or jsonb_typeof(arg#>'{after,revision}') is distinct from 'string' or arg#>>'{after,revision}' !~ '^[A-Za-z0-9_-]{1,128}$'))
  or arg->>'from' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or arg->>'to' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  or zone !~ '^(UTC|[A-Za-z_]+/[A-Za-z0-9_+/-]+)$'
 then return '{"status":400}'; end if;
 lo := (arg->>'from')::date::timestamp at time zone zone;
 hi := ((arg->>'to')::date+1)::timestamp at time zone zone;
 if lo>=hi or (lo is null and hi is null and (now() at time zone zone) is null) then return '{"status":400}'; end if;
 if mode='words' and term is not null then
   words := plainto_tsquery('simple',term);
   if numnode(words)=0 then return '{"status":400}'; end if;
 end if;
 if cursor_id is not null then
   if rev is distinct from arg#>>'{after,revision}' then return '{"status":409}'; end if;
   select occurred_at into anchor from public.message_index where record_id=cursor_id and vault_id=v;
   if not found then return '{"status":409}'; end if;
 end if;
 -- Include the candidate anchor in the filtered set. The first ID must match.
 select array_agg(record_id) into ids from (
   select m.record_id from public.message_index m
   where m.vault_id=v and m.owner_id=actor
    and (lo is null or m.occurred_at>=lo) and (hi is null or m.occurred_at<hi)
    and (arg->>'channel' is null or m.channel=arg->>'channel')
    and (arg->>'direction' is null or m.direction=arg->>'direction')
    and (not arg?'hasAttachment' or m.has_attachment=(arg->>'hasAttachment')::boolean)
    and (term is null or (mode='words' and m.search_vector @@ words)
       or (mode='phrase' and strpos(m.normalized_body,term)>0))
    and (person is null or
      (person->>'by'='name' and strpos(private.message_fold(m.label),private.message_fold(val))>0)
      or m.record_id in (
       select p.record_id from public.message_participants p where p.vault_id=v and p.owner_id=actor and not p.is_self
         and case when person->>'by'='name' then strpos(p.label_normalized,private.message_fold(val))>0
          else p.address_normalized=val or p.source_address=val or
            (p.address_kind='email' and p.address_normalized=lower(val)) end))
    and (anchor is null or case when oldest then (m.occurred_at,m.record_id)>=(anchor,cursor_id)
                               else (m.occurred_at,m.record_id)<=(anchor,cursor_id) end)
   order by case when oldest then m.occurred_at end asc,case when oldest then m.record_id end asc,
            m.occurred_at desc,m.record_id desc
   limit n+1+case when anchor is null then 0 else 1 end
 ) hits;
 if cursor_id is not null then
   if ids[1] is distinct from cursor_id then return '{"status":409}'; end if;
   ids := ids[2:];
 end if;
 if cardinality(ids)>n then next_cursor := jsonb_build_object('id',ids[n],'revision',rev); end if;
 return jsonb_build_object('action','search','revision',rev,'next',next_cursor,
     'items',private.message_hits(ids[1:n],term));
exception when data_exception then return '{"status":400}';
end $$;

create function private.message_anchor_check(arg jsonb, op text) returns integer
language plpgsql stable security invoker set search_path='' as $$
begin
 if public.my_vault() is null or not private.message_owner_confirmed() then return 403; end if;
 if jsonb_typeof(arg) is distinct from 'object' or arg->>'action' is distinct from op
   or octet_length(arg::text)>16384
   or arg - array['action','id','revision','before','after'] <> '{}'
   or (op='read' and arg ?| array['before','after'])
   or coalesce(arg->>'id','') !~* '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$'
   or jsonb_typeof(arg->'revision') is distinct from 'string'
   or arg->>'revision' !~ '^[A-Za-z0-9_-]{1,128}$'
   or (arg?'before' and jsonb_typeof(arg->'before')<>'number')
   or (arg?'after' and jsonb_typeof(arg->'after')<>'number') then return 400; end if;
 if arg->>'revision' is distinct from private.message_revision() then return 409; end if;
 return 200;
end $$;

create function public.message_context_v1(arg jsonb) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare
 check_status int := private.message_anchor_check(arg,'context');
 hit public.message_index;
 earlier uuid[]; later uuid[];
 b int; a int;
begin
 if check_status<>200 then return jsonb_build_object('status',check_status); end if;
 b := coalesce((arg->>'before')::int,10); a := coalesce((arg->>'after')::int,10);
 if b not between 0 and 20 or a not between 0 and 20 then return '{"status":400}'; end if;
 select * into hit from public.message_index where record_id=(arg->>'id')::uuid;
 if not found then return '{"status":404}'; end if;
 if hit.thread_quality='resolved' then
   select array_agg(record_id) into earlier from (
    select record_id from public.message_index where vault_id=hit.vault_id and owner_id=hit.owner_id
     and source_id=hit.source_id and thread_id=hit.thread_id and thread_quality='resolved'
     and (occurred_at,record_id)<(hit.occurred_at,hit.record_id)
    order by occurred_at desc,record_id desc limit b+1) x;
   select array_agg(record_id) into later from (
    select record_id from public.message_index where vault_id=hit.vault_id and owner_id=hit.owner_id
     and source_id=hit.source_id and thread_id=hit.thread_id and thread_quality='resolved'
     and (occurred_at,record_id)>(hit.occurred_at,hit.record_id)
    order by occurred_at,record_id limit a+1) x;
 end if;
 return jsonb_build_object('action','context','revision',arg->>'revision','anchorId',hit.record_id,
   'hasEarlier',coalesce(cardinality(earlier)>b,false),'hasLater',coalesce(cardinality(later)>a,false),
   'items',private.message_hits(array(select x from unnest(earlier[1:b]) with ordinality t(x,i) order by i desc)
    || array[hit.record_id] || later[1:a]));
exception when data_exception then return '{"status":400}';
end $$;

create function public.read_message_v1(arg jsonb) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare
 check_status int := private.message_anchor_check(arg,'read');
 hit public.message_index;
 people jsonb; spans jsonb; body text;
begin
 if check_status<>200 then return jsonb_build_object('status',check_status); end if;
 select * into hit from public.message_index where record_id=(arg->>'id')::uuid;
 if not found then return '{"status":404}'; end if;
 select jsonb_agg(jsonb_build_object('role',role,'label',label,'address',source_address,'isSelf',is_self,
    'basis',provenance) order by position) into people
 from public.message_participants where record_id=hit.record_id;
 select string_agg(content,'' order by ordinal),jsonb_agg(jsonb_build_object('passageId',id,
   'ordinal',ordinal,'start',stop-length(content),'end',stop,'locator',citation_locator) order by ordinal)
 into body,spans from (
  select *,sum(length(content)) over(order by ordinal) as stop
  from public.passages where record_id=hit.record_id
 ) chunks;
 if private.message_fold(body) is distinct from hit.normalized_body then return '{"status":503}'; end if;
 return jsonb_build_object('action','read','revision',arg->>'revision',
   'message',private.message_hits(array[hit.record_id])->0,'body',body,'subject',hit.subject,
   'participants',coalesce(people,'[]'),'attachmentKinds',hit.attachment_kinds,
   'locator',hit.locator,'citations',coalesce(spans,'[]'));
end $$;

create function public.message_coverage_v1() returns jsonb
language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('source',id,'through',last_synced_at,'review',sync_status='partial',
     'count',n,'first',first_at,'last',last_at) order by id),'[]')
 from public.sources join (
   select source_id,count(*) n,min(occurred_at) first_at,max(occurred_at) last_at
   from public.message_index group by source_id
 ) r on r.source_id=id where metadata->>'importer'='messages-v1'
$$;

revoke all on function private.message_revision(),private.message_hits(uuid[],text),
 private.message_anchor_check(jsonb,text),public.search_messages_v1(jsonb),public.message_context_v1(jsonb),
 public.read_message_v1(jsonb),public.message_coverage_v1() from public,anon,authenticated;
grant execute on function private.message_revision(),private.message_hits(uuid[],text),
 private.message_anchor_check(jsonb,text),public.search_messages_v1(jsonb),public.message_context_v1(jsonb),
 public.read_message_v1(jsonb),public.message_coverage_v1() to authenticated;
notify pgrst,'reload schema';
commit;
