-- Keep the private registry inaccessible through PostgREST in both environments.
-- Production uses text legacy user IDs; Development uses UUID user IDs.
revoke all on schema kms_private from public, anon, authenticated;
grant usage on schema kms_private to postgres, service_role;

-- The create-account RPC has the same signature in both environments.
revoke all on function public.kms_master_admin_create_account(uuid,uuid,text,text,text,uuid,text) from public, anon;
grant execute on function public.kms_master_admin_create_account(uuid,uuid,text,text,text,uuid,text) to authenticated;

-- The set-active RPC differs only in its target user ID type. Grant the exact
-- overload present in this database so this migration remains portable.
do $$
begin
  if to_regprocedure('public.kms_master_admin_set_account_active(uuid,text,boolean,uuid,text)') is not null then
    execute 'revoke all on function public.kms_master_admin_set_account_active(uuid,text,boolean,uuid,text) from public, anon';
    execute 'grant execute on function public.kms_master_admin_set_account_active(uuid,text,boolean,uuid,text) to authenticated';
  elsif to_regprocedure('public.kms_master_admin_set_account_active(uuid,uuid,boolean,uuid,text)') is not null then
    execute 'revoke all on function public.kms_master_admin_set_account_active(uuid,uuid,boolean,uuid,text) from public, anon';
    execute 'grant execute on function public.kms_master_admin_set_account_active(uuid,uuid,boolean,uuid,text) to authenticated';
  else
    raise exception 'No supported kms_master_admin_set_account_active overload found';
  end if;
end
$$;
