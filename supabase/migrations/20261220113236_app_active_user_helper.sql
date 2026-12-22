create or replace function public.app_is_active_user()
returns boolean
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $active$
  select exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid()
      and u.active = true
  );
$active$;
revoke all on function public.app_is_active_user() from public, anon;
grant execute on function public.app_is_active_user() to authenticated;
