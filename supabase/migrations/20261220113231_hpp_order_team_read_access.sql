-- Allow CS to read HPP configuration so regular orders can be calculated
-- during the normal order-save flow. Writes remain Owner-only.
begin;

drop policy if exists hpp_consumption_read_order_team on public.hpp_size_consumption;
create policy hpp_consumption_read_order_team
  on public.hpp_size_consumption
  for select
  to authenticated
  using (tenant_id = public.app_current_tenant_id() and public.onpoint_piecework_current_role() = any (array['owner'::text, 'cs'::text]));

drop policy if exists hpp_cost_rules_read_order_team on public.hpp_cost_rules;
create policy hpp_cost_rules_read_order_team
  on public.hpp_cost_rules
  for select
  to authenticated
  using (public.onpoint_piecework_current_role() = any (array['owner'::text, 'cs'::text]));

commit;
