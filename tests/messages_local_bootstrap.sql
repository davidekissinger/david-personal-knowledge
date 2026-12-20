-- For a NEW, DISPOSABLE LOCAL PostgreSQL cluster only. This emulates only
-- the two roles and Auth objects used by the test migrations.
begin;
do $$ begin
 if current_database()<>'messages_test' or inet_server_addr() not in ('127.0.0.1'::inet,'::1'::inet)
    or inet_server_addr() is null or exists(select from pg_namespace where nspname='auth')
   then raise exception 'Requires new local test database'; end if;
end $$;
create role authenticated;
create role anon;
create schema auth;
create table auth.users(id uuid primary key, email text, email_confirmed_at timestamptz);
create function auth.uid() returns uuid language sql stable security invoker set search_path='' as $$
 select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid
$$;
grant usage on schema auth to authenticated, anon;
commit;
