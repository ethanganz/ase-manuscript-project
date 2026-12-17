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
