-- Add tenant-independent usernames for the username/role login endpoint.
-- A global case-insensitive unique index is required because login does not
-- ask the user to select a tenant before authentication.
begin;

alter table public.users add column if not exists username text;

update public.users
set username = case lower(role)
  when 'owner' then 'onpoint_owner'
  when 'cs' then 'onpoint_cs'
  when 'produksi' then 'onpoint_produksi'
  else username
end
where username is null;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.users'::regclass
      and conname = 'users_username_format_check'
  ) then
    alter table public.users
      add constraint users_username_format_check
      check (username is null or username ~ '^[a-z0-9._-]{3,30}$');
  end if;
end $$;

create unique index if not exists users_username_lower_uidx
  on public.users (lower(username))
  where username is not null;

commit;
