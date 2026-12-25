-- Development database uses UUID users.user_id. Keep the private registry inaccessible
-- through PostgREST while allowing the verified caller JWT to invoke the Master Admin RPCs.
revoke all on schema kms_private from public, anon, authenticated;
grant usage on schema kms_private to postgres, service_role;

revoke all on function public.kms_master_admin_create_account(uuid,uuid,text,text,text,uuid,text) from public, anon;
grant execute on function public.kms_master_admin_create_account(uuid,uuid,text,text,text,uuid,text) to authenticated;

revoke all on function public.kms_master_admin_set_account_active(uuid,uuid,boolean,uuid,text) from public, anon;
grant execute on function public.kms_master_admin_set_account_active(uuid,uuid,boolean,uuid,text) to authenticated;
