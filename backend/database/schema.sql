-- ============================================================================
-- Complete database setup for the ASE Manuscript Project.
--
-- GENERATED FILE - do not edit. Change or add a file in migrations/ and run
--     python -m database.build_schema
-- from backend/.
--
-- How to use: open your Supabase project -> SQL Editor -> paste this whole file
-- -> Run. Every step is safe to run again, so it also brings an older database
-- up to date. Demo data is kept apart in seed/ and is not included here.
--
-- Contents, in the order they run:
--   001_collections_documents_pages.sql
--   002_places.sql
--   003_users_auth.sql
--   004_users_first_last_name.sql
--   005_reports.sql
--   006_collections_is_public.sql
--   007_users_email_verified.sql
--   008_page_lines.sql
--   009_text_lines.sql
--   010_places_official_id.sql
--   011_search_text_lines.sql
--   012_lock_down_client_roles.sql
-- ============================================================================


-- >>> migrations/001_collections_documents_pages.sql

create extension if not exists pgcrypto;

create table if not exists public.collections (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  description text,
  created_at  timestamptz not null default now()
);

create table if not exists public.documents (
  id                uuid primary key,
  collection_id     uuid not null references public.collections(id) on delete cascade,
  original_filename text not null,
  source_archive    text,
  file_type         text not null check (file_type in ('pdf', 'jpeg', 'png', 'heic')),
  size_bytes        bigint not null,
  sha256            text not null,
  status            text not null default 'uploaded',
  original_path     text not null,
  created_at        timestamptz not null default now()
);
create index if not exists documents_collection_idx on public.documents (collection_id);
create index if not exists documents_sha256_idx on public.documents (sha256);

create table if not exists public.pages (
  id            uuid primary key,
  document_id   uuid not null references public.documents(id) on delete cascade,
  collection_id uuid not null references public.collections(id) on delete cascade,
  page_number   integer not null,
  image_path    text not null,
  width         integer not null,
  height        integer not null,
  status        text not null default 'pending',
  created_at    timestamptz not null default now(),
  unique (document_id, page_number)
);
create index if not exists pages_document_idx on public.pages (document_id);

alter table public.collections enable row level security;
alter table public.documents   enable row level security;
alter table public.pages       enable row level security;


-- >>> migrations/002_places.sql

-- FEATURE 02: PLACES ON THE MAP
-- Goal: Store places found in our documents and connect them
-- to the pages where they appear.


-- STEP 1: CREATE THE PLACES TABLE
-- This table stores each place, such as Geneva or Paris.
-- Each place has a name, country, and optional map coordinates.

create table if not exists public.places (
  id           uuid primary key default gen_random_uuid(),
  -- Creates a unique ID for each place automatically.

  name         text not null,
  -- Stores the place name. It cannot be empty.

  country_code char(2),
  -- Stores the 2-letter country code, such as CH or FR.

  lat          double precision,
  -- Stores latitude: the north/south position on the map.

  lng          double precision,
  -- Stores longitude: the east/west position on the map.

  created_at   timestamptz not null default now(),
  -- Automatically saves when the place was added.

  constraint places_country_code_upper
  check (country_code is null or country_code = upper(country_code))
  -- Ensures the country code uses uppercase letters.
  -- Example: CH is accepted; ch is rejected.
);


-- STEP 2: CREATE THE PLACE_MENTIONS TABLE
-- This table records every time a place appears on a document page.
-- It connects a place to the page where it was found.
-- Example: Geneva appears on page 5 of a manuscript.

create table if not exists public.place_mentions (
  id         uuid primary key default gen_random_uuid(),
  -- Creates a unique ID for each occurrence of a place.

  place_id   uuid not null references public.places(id) on delete cascade,
  -- Connects this mention to a place in the places table.
  -- If that place is deleted, its mentions are deleted too.

  page_id    uuid not null references public.pages(id) on delete cascade,
  -- Connects the mention to a page in the pages table.
  -- If that page is deleted, its mentions are deleted too.

  snippet    text,
  -- Stores a short excerpt of text around the place name.
  -- This can be displayed when someone clicks the place.

  created_at timestamptz not null default now()
  -- Saves when this mention was recorded.
);


-- STEP 3: MAKE SEARCHING FASTER
-- These indexes help the database find mentions by page or by place
-- more quickly, especially when there is lots of data.

create index if not exists place_mentions_page_idx
  on public.place_mentions (page_id);

create index if not exists place_mentions_place_idx
  on public.place_mentions (place_id);


-- STEP 4: PROTECT THE TABLES
-- Enables Row-Level Security (RLS) on both tables.
-- This lets database security policies control who can access the data.
-- The comment below describes the intended protection:
-- only the backend service_role should use these tables.
-- IMPORTANT: Enabling RLS alone does not grant access exclusively
-- to service_role; permissions and security policies also matter.

alter table public.places enable row level security;
alter table public.place_mentions enable row level security;


-- STEP 5: CREATE A VIEW WITH ALL THE MAP INFORMATION
-- A view combines information from several tables into one result.
-- It connects each place mention to its place, page, and document.
-- This makes it easier for the backend to get everything the map needs.

create or replace view public.mention_details
with (security_invoker = true) as

select
  m.id as mention_id,
  -- ID of this particular mention.

  m.snippet,
  -- Text excerpt showing the context around the place.

  p.name as place_name,
  -- Name of the place, such as Geneva.

  p.country_code::text as country_code,
  -- Country code, such as CH or FR, returned as text.

  p.lat,
  p.lng,
  -- Coordinates used to position the place on the map.

  pg.id as page_id,
  pg.page_number,
  -- Identifies the page and its page number.

  d.id as document_id,
  d.original_filename as document_name,
  d.collection_id
  -- Identifies the original document and its collection.

from public.place_mentions m

join public.places p
  on p.id = m.place_id
-- Finds the place associated with each mention.

join public.pages pg
  on pg.id = m.page_id
-- Finds the page where the place was mentioned.

join public.documents d
  on d.id = pg.document_id;
-- Finds the document containing that page.


-- STEP 6: BLOCK PUBLIC-KEY USERS FROM READING THE VIEW
-- Removes all privileges on this view from the anon and authenticated
-- database roles. These are commonly used for unauthenticated and
-- signed-in client access in Supabase.
-- The backend can access it only if its role has the required privileges.

revoke all on public.mention_details from anon, authenticated;


-- >>> migrations/003_users_auth.sql

-- FEATURE 03: USER ACCOUNTS
-- Goal: Let people sign up and log in, and give every collection an owner.
-- Everyone can browse; only logged-in users can create collections, and only
-- the owner can upload into a collection.


-- STEP 1: CREATE THE USERS TABLE
-- Passwords are never stored, only a bcrypt hash made by the backend.

create table if not exists public.users (
  id            uuid primary key default gen_random_uuid(),
  -- Creates a unique ID for each user automatically.

  email         text not null unique,
  -- The login name. The backend stores it in lowercase.

  password_hash text not null,
  -- bcrypt hash of the password.

  display_name  text,
  -- Optional name shown in the app.

  created_at    timestamptz not null default now(),
  -- Saves when the account was created.

  constraint users_email_lower check (email = lower(email))
  -- Ensures "Anna@Mail.com" and "anna@mail.com" are the same account.
);


-- STEP 2: CONNECT COLLECTIONS TO THEIR OWNER
-- If a user is deleted, their collections (and, through the existing
-- cascades, their documents, pages and mentions) are deleted too.

alter table public.collections
  add column if not exists owner_id uuid references public.users(id) on delete cascade;

create index if not exists collections_owner_idx on public.collections (owner_id);

-- Collections created before this migration have no owner: everyone can
-- still see them, but nobody can upload into them. To give them to a user
-- after they have registered:
-- update public.collections
--   set owner_id = (select id from public.users where email = 'you@example.com')
--   where owner_id is null;


-- STEP 3: PROTECT THE TABLE
-- Only the backend (service_role key) may read password hashes.

alter table public.users enable row level security;
revoke all on public.users from anon, authenticated;


-- >>> migrations/004_users_first_last_name.sql

-- FEATURE 04: FIRST AND LAST NAME
-- Goal: Replace users.display_name with first_name and last_name.
--
-- Safe to run again: the rename only happens while display_name still exists.


-- STEP 1: RENAME display_name TO first_name

do $$
begin
  if exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'users' and column_name = 'display_name'
  ) then
    alter table public.users rename column display_name to first_name;
  end if;
end $$;


-- STEP 2: ADD last_name

alter table public.users
  add column if not exists last_name text;


-- >>> migrations/005_reports.sql

-- FEATURE 05: REPORTS
-- Goal: A logged-in user can report someone else's collection. The owner sees
-- the report as a notification on their profile, without learning who sent it.
--
-- Safe to run again: on a database that already has the reports table,
-- only the missing columns, constraints and indexes are added.


-- STEP 1: CREATE THE REPORTS TABLE

create table if not exists public.reports (
  id            uuid primary key default gen_random_uuid(),
  -- Creates a unique ID for each report automatically.

  collection_id uuid not null references public.collections(id) on delete cascade,
  -- Connects the report to a collection.
  -- If that collection is deleted, its reports are deleted too.

  created_at    timestamptz not null default now()
  -- Automatically saves when the report was created.
);


-- STEP 2: WHO REPORTED, AND WHY
-- Added with "alter table" so they also reach a reports table that was
-- created before these columns existed.

alter table public.reports
  add column if not exists reporter_id uuid references public.users(id) on delete cascade;
  -- The user who sent the report. Never shown to the collection owner.

alter table public.reports
  add column if not exists reason text not null default 'other';
  -- One of the fixed reasons below.

alter table public.reports
  add column if not exists details text;
  -- Optional free text from the reporter.

alter table public.reports
  add column if not exists read_at timestamptz;
  -- When the owner marked the notification as read. Null = unread.

alter table public.reports
  drop constraint if exists reports_reason_check;
alter table public.reports
  add constraint reports_reason_check
  check (reason in ('spam', 'inappropriate', 'copyright', 'misleading', 'other'));

alter table public.reports
  drop constraint if exists reports_details_length;
alter table public.reports
  add constraint reports_details_length check (char_length(details) <= 1000);


-- STEP 3: MAKE SEARCHING FASTER
-- Helps the database find all reports of a collection quickly.

create index if not exists reports_collection_idx
  on public.reports (collection_id);

-- One report per user and collection, so one person cannot flood an owner
-- with notifications.
create unique index if not exists reports_collection_reporter_uniq
  on public.reports (collection_id, reporter_id);


-- STEP 4: PROTECT THE TABLE
-- Only the backend (service_role key) may access reports.

alter table public.reports enable row level security;
revoke all on public.reports from anon, authenticated;


-- >>> migrations/006_collections_is_public.sql

-- FEATURE 06: PUBLIC AND PRIVATE COLLECTIONS
-- Goal: The owner chooses whether everyone can see a collection (public)
-- or only they can (private).


-- STEP 1: ADD THE IS_PUBLIC COLUMN
-- Existing collections become public, so nothing that is visible today
-- disappears after this migration.

alter table public.collections
  add column if not exists is_public boolean not null default true;
  -- true  = everyone can browse it.
  -- false = only the owner can see it. The backend enforces this.


-- STEP 2: MAKE SEARCHING FASTER
-- The collections list asks for "public ones, plus my own" on every visit.

create index if not exists collections_is_public_idx
  on public.collections (is_public);


-- >>> migrations/007_users_email_verified.sql

-- FEATURE 07: EMAIL VERIFICATION
-- Goal: A new account must confirm its email address before it can log in.
-- The backend emails a link (sent with Resend); opening it verifies the account.


-- STEP 1: ADD THE VERIFICATION COLUMNS

alter table public.users
  add column if not exists email_verified boolean not null default false;
  -- false = the user has not opened the link yet and cannot log in.

alter table public.users
  add column if not exists email_verified_at timestamptz;
  -- When the link was opened. Null while unverified.


-- STEP 2: KEEP EXISTING ACCOUNTS WORKING
-- Accounts created before this migration never got an email, so they are
-- treated as verified. Otherwise their owners would be locked out.

update public.users
  set email_verified = true,
      email_verified_at = coalesce(email_verified_at, now())
  where email_verified = false;


-- >>> migrations/008_page_lines.sql

-- FEATURE 08: LINE-BY-LINE TRANSCRIPTION
-- Goal: Store what the HTR-NLP pipeline reads from each page, one row per
-- handwritten line, and track how far the recognition of each page is.
--
-- Safe to run again.


-- STEP 1: TRACK THE RECOGNITION OF EACH PAGE
-- pages.status already exists. It now moves through:
--   pending  -> uploaded, nobody asked for recognition yet
--   queued   -> waiting for the recognition worker
--   running  -> the worker is reading the page right now
--   complete -> the lines are stored in page_lines
--   failed   -> something went wrong; htr_error says what

alter table public.pages
  add column if not exists htr_error       text;
alter table public.pages
  add column if not exists htr_width       integer;
alter table public.pages
  add column if not exists htr_height      integer;
  -- Size of the page image the line boxes refer to (after rotating it upright).
alter table public.pages
  add column if not exists htr_finished_at timestamptz;


-- STEP 2: ONE ROW PER LINE OF TEXT

create table if not exists public.page_lines (
  id         uuid primary key default gen_random_uuid(),

  page_id    uuid not null references public.pages(id) on delete cascade,
  -- If the page is deleted, its lines are deleted too.

  line_index integer not null,
  -- 0 = top line. Lines are shown in this order.

  text       text not null default '',
  -- The text the model read from this line. Empty if it read nothing.

  bbox       jsonb,
  -- [left, top, right, bottom] in pixels of the upright page image.

  polygon    jsonb,
  -- Outline of the line, [[x, y], ...], same pixel frame as bbox.

  places     jsonb not null default '[]'::jsonb,
  -- Place mentions found in this line: start, end (Unicode code points,
  -- end exclusive), text, place_link_status and the FULL list of
  -- official_place_candidates. Kept exactly as the pipeline returned it.

  created_at timestamptz not null default now(),

  unique (page_id, line_index)
);

create index if not exists page_lines_page_idx on public.page_lines (page_id);


-- STEP 3: PROTECT THE TABLE
-- Only the backend (service_role key) reads and writes this table.

alter table public.page_lines enable row level security;


-- >>> migrations/009_text_lines.sql

-- One row per transcribed line of handwriting.
create table if not exists public.text_lines (
  id                 uuid primary key default gen_random_uuid(),
  -- The uploaded page this line was read from. Empty until the line is linked
  -- to a page. Deleting the page deletes its lines.
  page_id            uuid references public.pages(id) on delete cascade,
  -- Identifiers assigned by the transcription system. source_line_id is the
  -- natural key: importing the same line twice updates it.
  source_document_id text,
  source_page_id     text,
  source_line_id     text not null unique,
  language           text,                 -- ISO 639-1 code, for example 'de' or 'la'
  text               text not null,        -- the transcribed line
  -- Search column kept up to date by Postgres. The 'simple' configuration does
  -- not cut word endings, which suits mixed German and Latin text.
  search             tsvector generated always as (to_tsvector('simple', text)) stored,
  created_at         timestamptz not null default now()
);

create index if not exists text_lines_search_idx on public.text_lines using gin (search);
create index if not exists text_lines_page_idx on public.text_lines (page_id);

-- Only the backend (service_role key) may read or write this table.
alter table public.text_lines enable row level security;

-- Just to test
-- insert into public.text_lines (source_line_id, language, text)
-- values ('test_1', 'la', 'Rex quidam Aphricanię exul factus vel');

-- select text from public.text_lines where search @@ plainto_tsquery('simple', 'exul');

-- delete from public.text_lines where source_line_id = 'test_1';


-- >>> migrations/010_places_official_id.sql

-- FEATURE 10: PLACES FOUND BY THE HANDWRITING RECOGNITION
-- Goal: When a page has been transcribed, the places in its text appear on the
-- country map. The map reads public.places and public.place_mentions, so the
-- backend now fills them.
--
-- Safe to run again.


-- STEP 1: REMEMBER WHICH OFFICIAL PLACE A ROW COMES FROM
-- The official Bullinger place list has its own ids (for example "l587" =
-- Zürich). Keeping it next to our own uuid means the same place is stored once,
-- however many pages mention it, and a page can be transcribed again without
-- creating duplicates.

alter table public.places
  add column if not exists official_place_id text;

-- A plain unique index (not a partial one), because the backend upserts on it.
-- Rows without an official id (like the demo data) can still repeat: in a
-- unique index, empty (null) values never count as equal.
create unique index if not exists places_official_place_id_key
  on public.places (official_place_id);


-- >>> migrations/011_search_text_lines.sql

-- Typo-tolerant, accent-blind search over transcribed lines.
--
-- * pg_trgm compares words by their three-letter pieces ("trigrams"), so a word
--   with one wrong letter, which handwriting recognition often produces, still matches.
-- * unaccent removes accents, so "Zurich" finds "Zürich" and "Basilea" finds "Basileę".

create extension if not exists pg_trgm with schema extensions;
create extension if not exists unaccent with schema extensions;

-- Generated columns and indexes need an IMMUTABLE function. unaccent itself is
-- only marked STABLE, so we wrap it with a fixed dictionary, which never changes.
create or replace function public.fold_text(input text)
returns text
language sql
immutable
parallel safe
strict
as $$ select lower(extensions.unaccent('extensions.unaccent'::regdictionary, input)) $$;

-- The line in lower case without accents. Postgres keeps it up to date.
alter table public.text_lines
  add column if not exists text_folded text generated always as (public.fold_text(text)) stored;

create index if not exists text_lines_folded_trgm_idx
  on public.text_lines using gin (text_folded extensions.gin_trgm_ops);

create or replace function public.search_text_lines(
  query_words text[],
  collection  uuid default null,
  max_results int  default 20
)
returns table (
  id uuid, page_id uuid, source_line_id text, language text, text text, score real
)
language sql
stable
set search_path = public, extensions
as $$
  with words as (
    select distinct public.fold_text(w) as w
      from unnest(query_words) as w
     where length(trim(w)) > 0
  )
  select t.id, t.page_id, t.source_line_id, t.language, t.text,
         -- A line scores the sum of its matching words' similarity (0 to 1 each),
         -- so a line that matches two query words beats a line that matches one.
         (select sum(word_similarity(words.w, t.text_folded))
            from words
           where words.w <% t.text_folded)::real as score
  from public.text_lines t
  where exists (select 1 from words where words.w <% t.text_folded)
    and (collection is null
         or t.page_id in (select p.id
                            from public.pages p
                            join public.documents d on d.id = p.document_id
                           where d.collection_id = collection))
  order by score desc, t.source_line_id
  limit greatest(1, least(max_results, 100));
$$;

-- Only the backend (service_role key) may call it.
revoke all on function public.search_text_lines(text[], uuid, int) from public, anon, authenticated;
grant execute on function public.search_text_lines(text[], uuid, int) to service_role;


-- >>> migrations/012_lock_down_client_roles.sql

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
