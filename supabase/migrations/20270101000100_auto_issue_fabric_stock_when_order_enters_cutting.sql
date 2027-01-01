-- Applied to the ONPOINT Development Supabase project.

-- Automatically issue regular-order fabric in KG when status changes to Potong Kain.

CREATE OR REPLACE FUNCTION public.financial_post_expense_journal(p_tenant_id uuid, p_journal_date date, p_description text, p_source_type text, p_source_id text, p_debit_account_id uuid DEFAULT NULL::uuid, p_credit_account_id uuid DEFAULT NULL::uuid, p_amount numeric DEFAULT NULL::numeric, p_reverse_journal_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
 v_journal_id uuid;
 v_number text;
 v_line record;
 v_line_no integer:=0;
 v_total_debit numeric(18,2):=0;
 v_total_credit numeric(18,2):=0;
 v_is_production_inventory_issue boolean:=false;
begin
 if auth.uid() is null or p_tenant_id is distinct from public.app_current_tenant_id() then
  raise exception 'Sesi atau tenant aktif tidak valid.';
 end if;

 if public.app_current_role()<>'owner' then
  if public.app_current_role()<>'produksi'
     or p_source_type is distinct from 'expense'
     or p_reverse_journal_id is not null
     or not exists (
       select 1
       from public.inventory_movements m
       join public.orders o
         on o.tenant_id=m.tenant_id and o.order_id=m.order_id
       join public.financial_accounts debit_account
         on debit_account.account_id=p_debit_account_id
        and debit_account.tenant_id=p_tenant_id
        and debit_account.account_code='5100'
       join public.financial_accounts credit_account
         on credit_account.account_id=p_credit_account_id
        and credit_account.tenant_id=p_tenant_id
        and credit_account.account_code='1310'
       where m.tenant_id=p_tenant_id
         and m.movement_type='ISSUE'
         and 'inventory-issue:'||m.movement_id::text=p_source_id
         and o.status='Potong Kain'
         and coalesce(m.total_cost,0)>0
         and abs(coalesce(m.total_cost,0)-coalesce(p_amount,0))<=0.01
     ) then
   raise exception 'Pencatatan jurnal pengeluaran hanya untuk Owner; Produksi hanya dapat mencatat HPP pemakaian kain order yang sah.';
  end if;
 end if;

 if p_journal_date is null or p_journal_date<date '2027-01-01' then
  raise exception 'Jurnal operasional resmi dimulai 1 Januari 2027.';
 end if;
 if exists(select 1 from public.financial_period_closures c where c.status='closed' and p_journal_date between c.period_start and c.period_end) then
  raise exception 'Periode keuangan sudah ditutup.';
 end if;
 if p_source_type not in ('expense','reversal') or nullif(trim(coalesce(p_source_id,'')),'') is null then
  raise exception 'Sumber jurnal pengeluaran tidak valid.';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(p_tenant_id::text||':'||p_source_type||':'||p_source_id,0));
 select j.journal_id into v_journal_id
 from public.financial_journals j
 where j.tenant_id=p_tenant_id and j.source_type=p_source_type and j.source_id=p_source_id and j.status<>'void'
 order by j.created_at desc limit 1;
 if v_journal_id is not null then return v_journal_id; end if;

 if p_reverse_journal_id is null then
  if p_amount is null or p_amount<=0 or p_debit_account_id is null or p_credit_account_id is null then
   raise exception 'Akun dan nominal jurnal pengeluaran wajib valid.';
  end if;
  if not exists(select 1 from public.financial_accounts a where a.account_id=p_debit_account_id and a.tenant_id=p_tenant_id and a.is_active
    and not exists(select 1 from public.financial_accounts c where c.tenant_id=p_tenant_id and c.parent_code=a.account_code)) then
   raise exception 'Akun debit kategori tidak valid untuk tenant aktif.';
  end if;
  if not exists(select 1 from public.financial_accounts a where a.account_id=p_credit_account_id and a.tenant_id=p_tenant_id and a.account_type='asset' and a.is_active
    and not exists(select 1 from public.financial_accounts c where c.tenant_id=p_tenant_id and c.parent_code=a.account_code)) then
   raise exception 'Akun kas/bank tidak valid untuk tenant aktif.';
  end if;
 elsif not exists(select 1 from public.financial_journals j where j.journal_id=p_reverse_journal_id and j.tenant_id=p_tenant_id and j.status='posted') then
  raise exception 'Jurnal asal untuk pembalikan tidak ditemukan atau belum posted.';
 end if;

 v_number:='FIN-'||to_char(p_journal_date,'YYYYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
 insert into public.financial_journals(journal_number,journal_date,description,source_type,source_id,status,created_by,tenant_id)
 values(v_number,p_journal_date,trim(p_description),p_source_type,p_source_id,'draft',auth.uid(),p_tenant_id)
 returning journal_id into v_journal_id;

 if p_reverse_journal_id is null then
  insert into public.financial_journal_lines(journal_id,line_number,account_id,line_description,debit,credit,tenant_id)
  values
   (v_journal_id,1,p_debit_account_id,trim(p_description),p_amount,0,p_tenant_id),
   (v_journal_id,2,p_credit_account_id,trim(p_description),0,p_amount,p_tenant_id);
  v_line_no:=2; v_total_debit:=p_amount; v_total_credit:=p_amount;
 else
  for v_line in select l.account_id,l.debit,l.credit,l.line_description from public.financial_journal_lines l
    where l.journal_id=p_reverse_journal_id order by l.line_number
  loop
   v_line_no:=v_line_no+1;
   insert into public.financial_journal_lines(journal_id,line_number,account_id,line_description,debit,credit,tenant_id)
   values(v_journal_id,v_line_no,v_line.account_id,'Pembalikan: '||coalesce(v_line.line_description,p_description),v_line.credit,v_line.debit,p_tenant_id);
   v_total_debit:=v_total_debit+v_line.credit; v_total_credit:=v_total_credit+v_line.debit;
  end loop;
 end if;
 if v_line_no<2 or abs(v_total_debit-v_total_credit)>0.01 then raise exception 'Jurnal pengeluaran tidak seimbang.'; end if;
 update public.financial_journals set status='posted',posted_at=now(),posted_by=auth.uid(),updated_at=now() where journal_id=v_journal_id;
 return v_journal_id;
end;
$function$


CREATE OR REPLACE FUNCTION public.onpoint_guard_order_fabric_header_after_issue()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
begin
 if exists (
  select 1 from public.inventory_movements m
  where m.tenant_id=OLD.tenant_id and m.order_id=OLD.order_id and m.movement_type='ISSUE'
 ) and (
  NEW.material_id is distinct from OLD.material_id
  or NEW.fabric_source is distinct from OLD.fabric_source
  or NEW.total_qty is distinct from OLD.total_qty
 ) then
  raise exception 'Bahan dan jumlah order terkunci karena kain sudah dipotong. Batalkan pemakaian stok melalui Owner sebelum mengubahnya.';
 end if;
 return NEW;
end;
$function$


CREATE OR REPLACE FUNCTION public.onpoint_guard_order_items_after_fabric_issue()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
 v_tenant uuid;
 v_order_id text;
begin
 if TG_OP='DELETE' then
  v_tenant:=OLD.tenant_id; v_order_id:=OLD.order_id;
 else
  v_tenant:=NEW.tenant_id; v_order_id:=NEW.order_id;
 end if;
 if exists (
  select 1 from public.inventory_movements m
  where m.tenant_id=v_tenant and m.order_id=v_order_id and m.movement_type='ISSUE'
 ) then
  raise exception 'Item/HPP order sudah dikunci karena kain telah dipotong dan stok sudah dikeluarkan. Batalkan pemakaian melalui Owner sebelum mengubah item.';
 end if;
 if TG_OP='DELETE' then return OLD; else return NEW; end if;
end;
$function$


CREATE OR REPLACE FUNCTION public.onpoint_issue_order_fabric_on_cutting(p_order_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
 v_tenant uuid := public.app_current_tenant_id();
 v_order public.orders%rowtype;
 v_stock public.stock%rowtype;
 v_existing public.inventory_movements%rowtype;
 v_stock_id text;
 v_snapshot_count integer;
 v_item_count integer;
 v_invalid_count integer;
 v_quantity numeric(16,4);
 v_movement_id uuid;
 v_journal_id uuid;
 v_inventory_account_id uuid;
 v_cogs_account_id uuid;
 v_amount numeric(16,2);
begin
 if auth.uid() is null or v_tenant is null or public.app_current_role() not in ('owner','produksi') then
  raise exception 'Hanya Owner/Produksi tenant aktif yang dapat memproses pemakaian kain.';
 end if;

 select * into v_order
 from public.orders
 where tenant_id=v_tenant and order_id=p_order_id
 for update;
 if not found then raise exception 'Order tidak ditemukan pada tenant aktif.'; end if;
 if coalesce(v_order.order_type,'REGULAR') <> 'REGULAR' then
  return jsonb_build_object('skipped',true,'reason','Bukan order reguler.');
 end if;
 if v_order.status <> 'Potong Kain' then
  raise exception 'Pemakaian kain hanya dapat diproses saat status Potong Kain.';
 end if;
 if coalesce(v_order.fabric_source,'ONPOINT') <> 'ONPOINT' then
  return jsonb_build_object('skipped',true,'reason','Kain bukan persediaan ONPOINT.');
 end if;
 if v_order.material_id is null and coalesce(v_order.kain,'') ~* '(tanpa kain|bawa sendiri)' then
  return jsonb_build_object('skipped',true,'reason','Order tidak memakai kain persediaan ONPOINT.');
 end if;
 if v_order.material_id is null then
  raise exception 'Order belum memilih Master Harga Bahan. Pemotongan stok kain dibatalkan.';
 end if;

 select count(*) into v_item_count
 from public.order_items i
 where i.tenant_id=v_tenant and i.order_id=p_order_id;

 select count(*),
        count(*) filter (where s.material_id is distinct from v_order.material_id
                          or s.fabric_kg_per_piece<=0 and s.qty>0),
        round(coalesce(sum(s.fabric_kg_per_piece*s.qty*(1+s.fabric_waste_percent/100)),0),4)
 into v_snapshot_count,v_invalid_count,v_quantity
 from public.order_item_hpp_snapshots s
 where s.tenant_id=v_tenant and s.order_id=p_order_id;

 if v_item_count<=0 or v_snapshot_count<>v_item_count then
  raise exception 'Snapshot HPP kain belum lengkap. Lengkapi kalkulasi HPP sebelum status Potong Kain.';
 end if;
 if v_invalid_count>0 then
  raise exception 'Snapshot HPP memiliki bahan berbeda atau konsumsi KG tidak valid.';
 end if;
 if exists (
   select 1 from public.order_items i
   left join public.order_item_hpp_snapshots s
     on s.tenant_id=i.tenant_id and s.order_id=i.order_id and s.item_id=i.item_id
   where i.tenant_id=v_tenant and i.order_id=p_order_id
     and (s.item_id is null or s.qty<>i.qty)
 ) then
  raise exception 'Jumlah item tidak sama dengan snapshot HPP. Hitung ulang HPP sebelum Potong Kain.';
 end if;
 if v_quantity<=0 then raise exception 'Total kebutuhan kain hasil HPP harus lebih dari 0 KG.'; end if;

 select m.stock_id into v_stock_id
 from public.hpp_material_rates m
 where m.tenant_id=v_tenant and m.material_id=v_order.material_id and m.active=true;
 if v_stock_id is null then
  raise exception 'Master bahan belum dihubungkan ke stok barang. Hubungkan bahan ke stok kain terlebih dahulu.';
 end if;

 select * into v_stock
 from public.stock
 where tenant_id=v_tenant and stock_id=v_stock_id
 for update;
 if not found then raise exception 'Stok kain yang terhubung tidak ditemukan.'; end if;
 if lower(trim(v_stock.unit)) not in ('kg','kilogram','kilograms') then
  raise exception 'Satuan stok kain harus KG. Satuan saat ini: %.',v_stock.unit;
 end if;

 select * into v_existing
 from public.inventory_movements
 where tenant_id=v_tenant and order_id=p_order_id and movement_type='ISSUE'
 for update;
 if found then
  if v_existing.stock_id<>v_stock_id or abs(v_existing.quantity-v_quantity)>0.0001 then
   raise exception 'Order sudah memiliki pemakaian stok dengan jumlah/bahan berbeda. Hubungi Owner untuk koreksi.';
  end if;
  select j.journal_id into v_journal_id
  from public.financial_journals j
  where j.tenant_id=v_tenant and j.source_type='expense'
    and j.source_id='inventory-issue:'||v_existing.movement_id::text and j.status='posted'
  order by j.created_at desc limit 1;
  if v_journal_id is null then raise exception 'Jurnal HPP pemakaian kain tidak ditemukan. Status tidak dapat dilanjutkan.'; end if;
  return jsonb_build_object('duplicate',true,'movement_id',v_existing.movement_id,'journal_id',v_journal_id,
    'quantity_kg',v_existing.quantity,'amount',v_existing.total_cost);
 end if;

 if v_stock.qty<v_quantity then
  raise exception 'Stok kain tidak cukup. Kebutuhan % KG, tersedia % KG.',v_quantity,v_stock.qty;
 end if;
 if v_stock.average_unit_cost<=0 then
  raise exception 'Harga rata-rata stok kain belum ditetapkan. Tetapkan nilai awal/pembelian sebelum Potong Kain.';
 end if;

 select account_id into v_inventory_account_id
 from public.financial_accounts
 where tenant_id=v_tenant and account_code='1310' and is_active
 order by account_id limit 1;
 select account_id into v_cogs_account_id
 from public.financial_accounts
 where tenant_id=v_tenant and account_code='5100' and is_active
 order by account_id limit 1;
 if v_inventory_account_id is null or v_cogs_account_id is null then
  raise exception 'Akun Persediaan (1310) atau HPP Bahan Baku (5100) belum tersedia.';
 end if;

 insert into public.inventory_movements(
  tenant_id,stock_id,movement_type,movement_date,quantity,unit,unit_cost,order_id,note,created_by
 ) values (
  v_tenant,v_stock_id,'ISSUE',current_date,v_quantity,v_stock.unit,v_stock.average_unit_cost,
  p_order_id,'Pemakaian kain otomatis saat status Potong Kain - order '||p_order_id,auth.uid()
 ) returning movement_id into v_movement_id;

 select total_cost into v_amount
 from public.inventory_movements
 where tenant_id=v_tenant and movement_id=v_movement_id;

 update public.stock
 set qty=qty-v_quantity,updated_at=now()
 where tenant_id=v_tenant and stock_id=v_stock_id;

 v_journal_id:=public.financial_post_expense_journal(
  v_tenant,current_date,'HPP pemakaian kain order '||p_order_id,
  'expense','inventory-issue:'||v_movement_id::text,
  v_cogs_account_id,v_inventory_account_id,v_amount,null
 );

 return jsonb_build_object('duplicate',false,'movement_id',v_movement_id,'journal_id',v_journal_id,
  'quantity_kg',v_quantity,'amount',v_amount,'stock_remaining',v_stock.qty-v_quantity);
end;
$function$


CREATE OR REPLACE FUNCTION public.onpoint_orders_issue_fabric_after_cutting()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
begin
 perform public.onpoint_issue_order_fabric_on_cutting(NEW.order_id);
 return NEW;
end;
$function$


DROP TRIGGER IF EXISTS trg_onpoint_issue_fabric_after_cutting ON public.orders;

CREATE TRIGGER trg_onpoint_issue_fabric_after_cutting AFTER UPDATE OF status ON public.orders FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status='Potong Kain') EXECUTE FUNCTION public.onpoint_orders_issue_fabric_after_cutting();

DROP TRIGGER IF EXISTS trg_onpoint_guard_order_items_after_fabric_issue ON public.order_items;

CREATE TRIGGER trg_onpoint_guard_order_items_after_fabric_issue BEFORE INSERT OR UPDATE OR DELETE ON public.order_items FOR EACH ROW EXECUTE FUNCTION public.onpoint_guard_order_items_after_fabric_issue();

DROP TRIGGER IF EXISTS trg_onpoint_guard_order_hpp_snapshots_after_fabric_issue ON public.order_item_hpp_snapshots;

CREATE TRIGGER trg_onpoint_guard_order_hpp_snapshots_after_fabric_issue BEFORE INSERT OR UPDATE OR DELETE ON public.order_item_hpp_snapshots FOR EACH ROW EXECUTE FUNCTION public.onpoint_guard_order_items_after_fabric_issue();

DROP TRIGGER IF EXISTS trg_onpoint_guard_order_fabric_header_after_issue ON public.orders;

CREATE TRIGGER trg_onpoint_guard_order_fabric_header_after_issue BEFORE UPDATE OF material_id,fabric_source,total_qty ON public.orders FOR EACH ROW EXECUTE FUNCTION public.onpoint_guard_order_fabric_header_after_issue();

REVOKE ALL ON FUNCTION public.onpoint_issue_order_fabric_on_cutting(text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.onpoint_orders_issue_fabric_after_cutting() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.onpoint_guard_order_items_after_fabric_issue() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.onpoint_guard_order_fabric_header_after_issue() FROM PUBLIC, anon, authenticated;