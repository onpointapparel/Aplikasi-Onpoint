-- Defense in depth: the Master Admin registry is private and has no direct client grants.
-- With RLS enabled and no client policies, direct access remains default-deny.
-- SECURITY DEFINER membership checks execute as the owning database role.
alter table kms_private.master_admins enable row level security;
