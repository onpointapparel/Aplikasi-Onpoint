alter table public.community_projects add column if not exists deleted_at timestamptz;
create index if not exists community_projects_active_created_idx on public.community_projects (created_at desc) where deleted_at is null;
create or replace function public.community_soft_delete_project(p_project_id uuid)
returns jsonb language plpgsql security definer set search_path = public, auth, pg_temp
as $function$
begin
  if public.community_current_role() is distinct from 'owner' then
    raise exception 'Hanya Owner yang dapat mengarsipkan proyek.' using errcode = '42501';
  end if;
  update public.community_projects set deleted_at = now(), updated_at = now(), updated_by = auth.uid()
   where project_id = p_project_id and deleted_at is null;
  if not found then
    return jsonb_build_object('success', false, 'message', 'Proyek tidak ditemukan atau sudah diarsipkan.');
  end if;
  return jsonb_build_object('success', true);
end;
$function$;
revoke all on function public.community_soft_delete_project(uuid) from public;
grant execute on function public.community_soft_delete_project(uuid) to authenticated;