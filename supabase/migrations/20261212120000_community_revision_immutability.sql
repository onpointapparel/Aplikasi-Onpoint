-- Make Community Order revision history append-only at both privilege and trigger layers.
-- Additive safety fix; apply only through the reviewed migration process.
begin;

revoke update, delete, truncate
  on table public.community_deposit_revisions
  from public, anon, authenticated;

create or replace function public.community_block_revision_mutation()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  raise exception 'Riwayat revisi Order Komunitas bersifat permanen dan tidak dapat diubah atau dihapus.'
    using errcode = '55000';
end
$$;

drop trigger if exists trg_community_revisions_immutable
  on public.community_deposit_revisions;

create trigger trg_community_revisions_immutable
before update or delete on public.community_deposit_revisions
for each row execute function public.community_block_revision_mutation();

comment on function public.community_block_revision_mutation()
  is 'Blocks UPDATE/DELETE on Community Order revision audit rows.';

commit;
