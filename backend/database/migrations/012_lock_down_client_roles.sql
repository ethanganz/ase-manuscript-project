-- FEATURE 12: DATABASE ACCESS ONLY THROUGH THE BACKEND
-- Goal: Make the database itself refuse every request that does not come from
-- the backend, so a bug in the Python access checks or a leaked public (anon)
-- key cannot expose private collections, users or reports.
--
-- How access works in this project:
--   * The browser never talks to Supabase. It only talks to our FastAPI backend.
--   * The backend connects with the service_role (secret) key and checks in
--     Python who may see what (public/private collections, owners).
--   * Login is our own (users table + JWT cookie), not Supabase Auth, so inside
--     Postgres there is no "current user" (auth.uid() is always empty).
--     Per-owner RLS policies would therefore have nothing to compare with.
--
-- So the second line of defence is "deny everything to the client roles":
--   anon          = someone using the public Supabase key
--   authenticated = someone logged in through Supabase Auth (not used here)
-- service_role bypasses RLS and keeps full access, so the backend is unaffected.
--
-- Safe to run again.


-- STEP 1: REMOVE THE OLD PROTOTYPE TABLE
-- public.names came from the first prototype (a form that stored names). Its
-- policy let anyone with the public key read and write it. The /api/names
-- endpoint that used it has been removed.

drop table if exists public.names;


-- STEP 2: ROW LEVEL SECURITY ON EVERY TABLE
-- Already enabled by the earlier migrations; repeated here so this file alone
-- shows the full picture.

alter table public.users          enable row level security;
alter table public.collections    enable row level security;
alter table public.documents      enable row level security;
alter table public.pages          enable row level security;
alter table public.page_lines     enable row level security;
alter table public.text_lines     enable row level security;
alter table public.places         enable row level security;
alter table public.place_mentions enable row level security;
alter table public.reports        enable row level security;


-- STEP 3: AN EXPLICIT "DENY" POLICY PER TABLE
-- With RLS on and no policy, Postgres already returns no rows. A restrictive
-- policy that is always false states that on purpose, so nobody later adds a
-- permissive policy (for example "allow all") and opens a table by accident:
-- restrictive policies are combined with AND, so this one always wins.

do $$
declare
  t text;
begin
  foreach t in array array[
    'users', 'collections', 'documents', 'pages', 'page_lines',
    'text_lines', 'places', 'place_mentions', 'reports'
  ] loop
    execute format('drop policy if exists "deny client roles" on public.%I', t);
    execute format(
      'create policy "deny client roles" on public.%I as restrictive '
      'for all to anon, authenticated using (false) with check (false)',
      t
    );
  end loop;
end $$;


-- STEP 4: NO TABLE PRIVILEGES FOR THE CLIENT ROLES
-- RLS filters rows; these revokes refuse the request before it even gets
-- there. Views (mention_details) do not have RLS of their own, so the revoke
-- is what protects them.

revoke all on all tables    in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

-- Tables created later in this schema start without client access too.
alter default privileges in schema public revoke all on tables    from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;


-- To check (should list no grants for anon / authenticated):
-- select table_name, grantee, privilege_type
--   from information_schema.role_table_grants
--  where table_schema = 'public' and grantee in ('anon', 'authenticated');
