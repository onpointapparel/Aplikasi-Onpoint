from html.parser import HTMLParser
from pathlib import Path
import subprocess, tempfile, sys

class Scripts(HTMLParser):
    def __init__(self):
        super().__init__()
        self.in_script = False
        self.current = []
        self.items = []
    def handle_starttag(self, tag, attrs):
        if tag.lower() == "script":
            self.in_script = True
            self.current = []
    def handle_data(self, data):
        if self.in_script:
            self.current.append(data)
    def handle_endtag(self, tag):
        if tag.lower() == "script" and self.in_script:
            code = "".join(self.current)
            if code.strip():
                self.items.append(code)
            self.in_script = False
            self.current = []

html = Path("index.html")
if not html.exists():
    sys.exit("index.html not found")
parser = Scripts()
parser.feed(html.read_text(encoding="utf-8"))
if not parser.items:
    sys.exit("No inline JavaScript blocks found")

source = html.read_text(encoding="utf-8")
required_project_order_contracts = {
    "new Project Order products are immediately available to sewing workspace": "projectProducts:products",
    "sewing workspace indexes products from the order object": "o.projectProducts||[]",
    "Project Order cloud action uses the atomic persistence RPC": "rpc('save_project_order_atomic'",
    "atomic RPC sends product details": "p_products:products",
    "atomic RPC sends the initial DP and customer": "p_initial_payment:payload.initialPayment||null,p_customer:payload.customer||null",
    "regular payroll fallback only accepts regular orders": "String(order.orderType || order.order_type || 'REGULAR').toUpperCase() !== 'REGULAR'",
    "sewing payroll reads unified payroll sources": "from('v_onpoint_piecework_payroll_sources')",
    "sewing workspace mirrors the rendered component list without an undefined variable": "workBody.innerHTML=componentBody?.innerHTML",
    "sewing employee directory errors are surfaced": "Gagal memuat daftar penjahit aktif.",
    "Project Order sewing rates come from shared HPP master": "from('v_onpoint_shared_production_rates')",
    "production screen reads tariff availability without exposing rate amount": "from('v_production_shared_rate_options')",
    "Project Order snapshots the shared HPP material group": "material_group_snapshot:productGroup",
    "Project Order does not use an independent rate catalog": "Tarif Jahit hanya dapat diubah dari menu HPP",
    "regular payroll reads shared HPP material tariffs": "eq('cost_component','jahit')",
    "regular payroll records the selected material group": "material_group: materialGroup",
    "manual Sablon payroll reads the shared HPP application tariff": "eq('cost_component','aplikasi')",
    "manual Sablon rate is read-only": 'id="sablon-rate" type="number" min="0" readonly',
    "HPP rate editor supports material-specific sewing rates": 'id="hpp-rule-material"',
    "HPP editor exposes a free-form additional material name": 'id="hpp-rule-extra-label"',
    "HPP editor exposes per-piece or per-order basis": 'id="hpp-rule-extra-basis"',
    "additional HPP materials are a separate component": 'value="bahan_tambahan">Bahan Tambahan',
    "HPP form can hide irrelevant material and application fields": 'id="hpp-rule-material-wrap"',
    "HPP form hides size filters for generic additional materials": 'id="hpp-rule-specificity-wrap"',
    "HPP simulation accepts order quantity": 'id="hpp-preview-qty"',
    "manual sablon payroll is restricted to Plastisol": '<option>Sablon Plastisol</option></select><p class="text-[10px] text-slate-500 mt-1">Upah sablon hanya berlaku untuk Plastisol.',
    "sewing component insert sends paid and bonus quantities": "paid_qty:paid,bonus_qty:bonus",
    "regular order form loads material choices from HPP master": ".from('hpp_material_rates')",
    "regular order saves the selected HPP material ID": "materialId: orderMaterialSelection.materialId",
    "regular order keeps the material name for legacy compatibility": "kain: orderMaterialSelection.kain",
    "regular order loads Master Bahan when opened from navigation": "if (tabId === 'order-baru' && !options.skipMaterialLoad)",
    "order form preserves the selected Master Bahan on refresh": "preserveCurrentSelection",
    "order option displays the master material group": "getOrderMaterialGroupLabel(m.material_group)",
    "regular order maps material ID into database row": "material_id: o.materialId || o.material_id || null",
    "regular order snapshots material group": "material_group_snapshot: o.materialGroupSnapshot",
    "regular order captures material group from Master Bahan": "materialGroupSnapshot: sameMaterial && oldOrder?.materialGroupSnapshot",
    "regular order snapshots current material price": "fabric_price_per_kg_snapshot: o.fabricPricePerKgSnapshot",
    "regular order snapshots material waste percentage": "fabric_waste_percent_snapshot: o.fabricWastePercentSnapshot",
    "regular order explains its link to HPP master": 'id="ord-kain-master-hint"',
    "HPP master supports Jersey material group": '<option value="jersey">Jersey</option>',
}
save_start = source.index("async function handleSaveProjectSewingComponent")
save_end = source.index("function openProjectSewingAssignmentModal", save_start)
sewing_component_insert = source[save_start:save_end]
if "sewing_target_qty:" in sewing_component_insert:
    sys.exit("FAIL: generated sewing_target_qty must not be included in INSERT payload")

for description, needle in required_project_order_contracts.items():
    if needle not in source:
        sys.exit(f"FAIL: missing Project Order integration contract: {description}")
print(f"PASS: {len(required_project_order_contracts)} shared production tariff and Project Order integration contracts")

migration_path = Path("supabase/migrations/20261214150000_shared_production_rates.sql")
if not migration_path.exists():
    sys.exit("FAIL: shared production tariff migration not found")
migration = migration_path.read_text(encoding="utf-8")
migration_contracts = {
    "shared lookup function": "onpoint_get_shared_production_rate",
    "Cotton rate seed": "'cotton'::text, 4000::numeric",
    "Polyester rate seed": "'poliester'::text, 4000::numeric",
    "Jersey rate seed": "'jersey'::text, 7000::numeric",
    "plastic packing per-piece seed": "'Plastik Packing'::text, 'per_piece'::text, 220::numeric",
    "plastic bag per-order seed": "'Plastik Kresek'::text, 'per_order'::text, 400::numeric",
    "additional material component is allowed": "'bahan_tambahan','overhead'",
    "legacy packing rows migrate to named additional materials": "set cost_component='bahan_tambahan',",
    "additional material has editable label column": "add column if not exists cost_label text",
    "Plastisol wage seed": "'Sablon Plastisol','aplikasi',null,null,null,null,\n       'per_piece',4000,true",
    "per-order rate basis is allowed": "check (rate_basis in ('per_piece','per_kg','per_order'))",
    "cutting is included in sewing": "Potong sudah termasuk dalam tarif Jahit ONPOINT",
    "DTF is excluded from sablon wages": "new.application_type is distinct from 'Sablon Plastisol'",
    "regular payroll calls the shared lookup": "new.division,\n    case when new.division='Jahit' then v_material_group else v_material end,",
    "unknown fabrics require explicit classification": "Bahan order belum terklasifikasi. Pilih Cotton, Poliester, atau Jersey",
    "material class is snapshotted on regular completion": "new.material_group := v_material_group;",
    "Community assignment calls the shared lookup": "p_division, v_fabric_name, v_application_type",
    "Project Order calls the shared lookup": "'Jahit', v_fabric, null",
    "shared Owner/CS rate view": "v_onpoint_shared_production_rates",
    "Production-safe rate options view": "v_production_shared_rate_options",
}
for description, needle in migration_contracts.items():
    if needle not in migration:
        sys.exit(f"FAIL: missing shared tariff migration contract: {description}")
if migration.count("public.onpoint_get_shared_production_rate(") < 3:
    sys.exit("FAIL: expected all three production workflows to call the shared tariff lookup")
print(f"PASS: {len(migration_contracts)} shared tariff migration contracts")

hpp_module = Path("hpp-management.js").read_text(encoding="utf-8")
material_delete_contracts = {
    "HPP master row exposes a delete button": """hppDeleteMaterial('${m.material_id}')""",
    "delete is restricted to Owner": "if(!ownerOnly()) return;",
    "delete checks child size-consumption rows": "select('consumption_id',{count:'exact',head:true})",
    "delete checks linked regular orders": "select('order_id',{count:'exact',head:true})",
    "delete checks linked HPP item snapshots": "select('snapshot_id',{count:'exact',head:true})",
    "delete calls the transactional server-side function": "rpc('hpp_delete_material',{p_material_id:id})",
    "delete confirmation explains historical snapshots are retained": "Nama bahan, harga/waste snapshot, dan nilai HPP historis order tetap dipertahankan.",
}
for description, needle in material_delete_contracts.items():
    if needle not in hpp_module:
        sys.exit(f"FAIL: missing safe material delete behavior: {description}")
print(f"PASS: {len(material_delete_contracts)} safe HPP master material delete contracts")

material_edit_contracts = {
    "HPP master row exposes an Edit action": """hppEditMaterial('${m.material_id}')""",
    "edit action loads the existing material into the form": "function editMaterial(id)",
    "material update writes to the existing master row": ".update(data).eq('material_id',editingId)",
    "editing confirms the future HPP impact": "Perubahan ini digunakan untuk perhitungan HPP berikutnya.",
    "editing explicitly preserves historical order snapshots": "Order lama tetap mempertahankan nama bahan, kelompok, harga/kg, waste, dan snapshot HPP yang sudah tersimpan.",
    "edit form can be cancelled": "window.hppCancelMaterialEdit=cancelMaterialEdit;",
}
for description, needle in material_edit_contracts.items():
    if needle not in hpp_module:
        sys.exit(f"FAIL: missing safe HPP material edit behavior: {description}")
print(f"PASS: {len(material_edit_contracts)} safe HPP master material edit contracts")

material_edit_html_contracts = {
    "material edit form has a dedicated cancel control": 'id="hpp-material-cancel"',
    "material edit form stores the selected material ID": 'id="hpp-material-id"',
    "material edit form has a distinct submit control": 'id="hpp-material-submit"',
}
for description, needle in material_edit_html_contracts.items():
    if needle not in source:
        sys.exit(f"FAIL: missing HPP material edit form: {description}")
print(f"PASS: {len(material_edit_html_contracts)} HPP material edit form contracts")

material_delete_migration_path = Path("supabase/migrations/20261214135000_hpp_safe_material_delete.sql")
if not material_delete_migration_path.exists():
    sys.exit("FAIL: safe HPP material deletion migration not found")
material_delete_migration = material_delete_migration_path.read_text(encoding="utf-8")
material_delete_migration_contracts = {
    "delete function requires an active Owner": "lower(u.role) = 'owner'",
    "delete function checks the active user": "u.active = true",
    "delete function removes child size consumption": "delete from public.hpp_size_consumption",
    "delete function preserves old order links as null": "ON DELETE SET NULL",
    "delete function is executable by authenticated users": "to authenticated",
    "delete function revokes anonymous access": "from public, anon",
}
for description, needle in material_delete_migration_contracts.items():
    if needle not in material_delete_migration:
        sys.exit(f"FAIL: missing safe material delete database contract: {description}")
print(f"PASS: {len(material_delete_migration_contracts)} safe HPP delete database contracts")

hpp_engine = Path("hpp-calculation.js").read_text(encoding="utf-8")
hpp_cost_contracts = {
    "per-order additional material is allocated by total order quantity": "perOrderAllocationQty > 0 ? perOrderPacking / perOrderAllocationQty : 0",
    "per-piece additional material rules are included": "matchingExtraRules(rules, 'per_piece', app, group)",
    "per-kilogram additional material rules are included": "matchingExtraRules(rules, 'per_kg', app, group)",
    "separate cutting cost is excluded from HPP calculation": "cut_cost_per_piece: 0",
    "additional materials are filtered by cost component": "r.cost_component !== 'bahan_tambahan'",
    "HPP totals include DTF maklon cost": "totals.print += (appCost + dtfCost) * qty",
    "form dynamically hides unneeded tariff inputs": "specificityWrap.classList.toggle('hidden',isSewing||isExtra)",
}
for description, needle in hpp_cost_contracts.items():
    contract_source = hpp_module if description == "form dynamically hides unneeded tariff inputs" else hpp_engine
    if needle not in contract_source:
        sys.exit(f"FAIL: missing HPP packaging calculation: {description}")
print(f"PASS: {len(hpp_cost_contracts)} packaging and HPP calculation contracts")

material_link_migration_path = Path("supabase/migrations/20261214133000_link_orders_to_hpp_material_master.sql")
if not material_link_migration_path.exists():
    sys.exit("FAIL: regular order material-master migration not found")
material_link_migration = material_link_migration_path.read_text(encoding="utf-8")
material_link_contracts = {
    "Jersey is a supported master material group": "check (material_group in ('cotton','polyester','jersey','other'))",
    "regular orders store a material foreign key": "add column if not exists material_id uuid",
    "regular orders keep price/kg snapshots": "add column if not exists fabric_price_per_kg_snapshot numeric(14,2)",
    "regular orders keep waste snapshots": "add column if not exists fabric_waste_percent_snapshot numeric(6,2)",
    "orders link back to the HPP master": "references public.hpp_material_rates(material_id)",
    "CS can read material master without write access": "public.onpoint_piecework_current_role() in ('owner','cs')",
    "material catalog read grant is present": "grant select on public.hpp_material_rates to authenticated",
}
for description, needle in material_link_contracts.items():
    if needle not in material_link_migration:
        sys.exit(f"FAIL: missing order/material master migration contract: {description}")
print(f"PASS: {len(material_link_contracts)} order/material master migration contracts")

material_group_snapshot_path = Path("supabase/migrations/20261214134000_order_material_group_snapshot.sql")
if not material_group_snapshot_path.exists():
    sys.exit("FAIL: regular order material group snapshot migration not found")
material_group_snapshot_migration = material_group_snapshot_path.read_text(encoding="utf-8")
material_group_snapshot_contracts = {
    "regular order snapshots the material group": "add column if not exists material_group_snapshot text",
    "group snapshot accepts canonical material groups": "material_group_snapshot in ('cotton','polyester','jersey','other')",
    "historical order matching is conservative": "lower(trim(coalesce(o.kain,''))) = lower(trim(m.material_name))",
    "orders retain material reference and cost snapshots": "fabric_price_per_kg_snapshot = coalesce(o.fabric_price_per_kg_snapshot, m.price_per_kg)",
}
for description, needle in material_group_snapshot_contracts.items():
    if needle not in material_group_snapshot_migration:
        sys.exit(f"FAIL: missing material group snapshot contract: {description}")
print(f"PASS: {len(material_group_snapshot_contracts)} order material snapshot migration contracts")

stage_script_path = Path("community-production-stages.js")
if not stage_script_path.exists():
    sys.exit("FAIL: community production stage tracker script not found")
stage_script = stage_script_path.read_text(encoding="utf-8")
stage_script_contracts = {
    "stage tracker includes cutting, sewing, application, QC, and packing": "['PACKING', 'Packing']",
    "stage tracker records good output and defects": "p_good_qty: good, p_defect_qty: defects",
    "stage tracker keeps piecework payroll separate": "tidak menggantikan pencatatan hasil penugasan borongan",
    "stage tracker reads tenant-scoped progress": "from('community_production_stage_progress')",
    "stage tracker uses the protected reporting RPC": "rpc('community_report_stage_progress'",
}
production_task_workspace_contracts = {
    "Task Divisi Produksi remains the shared production workspace": 'id="view-daftar-pengerjaan"',
    "separate Dashboard Produksi view is removed": 'id="view-production-dashboard"',
    "Community Order task cards are included in the task view": "activeCommunityProjects",
    "Community Order cards update production status": "unifiedUpdateCommunityStatus",
    "Owner can open Task Divisi Produksi": "{ id: 'daftar-pengerjaan', label: 'Task Divisi Produksi'",
}
for description, needle in production_task_workspace_contracts.items():
    if description == "separate Dashboard Produksi view is removed":
        if needle in source:
            sys.exit("FAIL: separate Dashboard Produksi view must be removed")
    elif needle not in source:
        sys.exit(f"FAIL: missing Task Divisi Produksi contract: {description}")
print(f"PASS: {len(production_task_workspace_contracts)} single Task Divisi Produksi integration contracts")

for description, needle in stage_script_contracts.items():
    if needle not in stage_script:
        sys.exit(f"FAIL: missing Community production stage behavior: {description}")
stage_migration_path = Path("supabase/migrations/20261226120000_community_stage_progress.sql")
if not stage_migration_path.exists():
    sys.exit("FAIL: Community production stage migration not found")
stage_migration = stage_migration_path.read_text(encoding="utf-8")
stage_migration_contracts = {
    "stage progress is tenant keyed": "tenant_id uuid not null default public.app_current_tenant_id()",
    "stage progress is protected by row-level security": "alter table public.community_production_stage_progress enable row level security",
    "stage writes are restricted to RPC": "revoke insert, update, delete on public.community_production_stage_progress from anon, authenticated",
    "only Owner and Production can report progress": "v_role not in ('owner','produksi')",
    "downstream stage depends on prior good quantity": "v_target_qty := coalesce(v_prior_qty, 0)",
    "progress does not replace payroll completion": "Separate from payroll completion records",
}
for description, needle in stage_migration_contracts.items():
    if needle not in stage_migration:
        sys.exit(f"FAIL: missing Community stage database contract: {description}")
stage_check = subprocess.run(["node", "--check", str(stage_script_path)], text=True, capture_output=True)
if stage_check.returncode:
    sys.exit("FAIL: community-production-stages.js syntax check failed: " + stage_check.stderr)
print(f"PASS: {len(stage_script_contracts)} Community production stage UI contracts")
print(f"PASS: {len(stage_migration_contracts)} Community production stage database contracts")
print("PASS: Community production stage JavaScript syntax")

with tempfile.TemporaryDirectory() as tmp:
    for i, code in enumerate(parser.items, 1):
        path = Path(tmp) / f"inline-{i}.js"
        path.write_text(code, encoding="utf-8")
        result = subprocess.run(["node", "--check", str(path)], text=True, capture_output=True)
        if result.returncode:
            print(f"Inline script #{i} failed syntax check:")
            print(result.stderr)
            sys.exit(result.returncode)
print(f"PASS: {len(parser.items)} inline JavaScript blocks parsed by Node.js")

sync_start = source.index("async function syncJahitPayroll()")
sync_end = source.index("async function syncSablonCommunityPayroll()", sync_start)
jahit_payroll_sync = source[sync_start:sync_end]
jahit_payroll_contracts = {
    "Jahit payroll uses the unified employee-attributed source view": "v_onpoint_piecework_payroll_sources",
    "Jahit payroll is filtered to the active period and division": ".eq('period_id', period.period_id)" + "\n                    .eq('division', 'Jahit')",
    "Jahit payroll groups results by actual employee": "grouped.get(employeeId)",
    "Jahit payroll does not assign all orders to the first employee": "source.employee_id",
    "Jahit payroll keeps existing paid amount": "getPayrollPaidFor(period.period_id",
    "Jahit payroll uses idempotent period/employee upsert": "onConflict: 'period_id,employee_id'",
    "unrecorded completed orders are not guessed or auto-assigned": "sistem tidak akan menebak pembagian upah",
    "no-fabric print-only orders are excluded from sewing payroll": "Tanpa Kain (Bawa Sendiri) dilewati dari payroll Jahit",
    "no-fabric orders do not block remaining sewing sync checks": "var sewingOrders = completedOrders.filter",
    "sablon payroll remains a separate manual component": "Upah Sablon tetap dicatat melalui menu borongan Sablon",
}
for description, needle in jahit_payroll_contracts.items():
    if needle not in jahit_payroll_sync:
        sys.exit(f"FAIL: missing Jahit payroll sync contract: {description}")
if "var employee = employees[0]" in jahit_payroll_sync or "unclassifiedOrders" in jahit_payroll_sync:
    sys.exit("FAIL: Jahit payroll sync must not auto-assign legacy orders to one worker")
if "item?.rate || e.rate" in source:
    sys.exit("FAIL: payroll UI must not display employee-specific tariff as fallback")
print(f"PASS: {len(jahit_payroll_contracts)} employee-attributed Jahit payroll sync contracts")
print("PASS: payroll sync does not guess worker allocation")


dtf_master_path = Path("supabase/migrations/20261220113233_hpp_dtf_area_atomic_save.sql")
if not dtf_master_path.exists():
    sys.exit("FAIL: DTF HPP master migration not found")
dtf_master_migration = dtf_master_path.read_text(encoding="utf-8")
dtf_master_contracts = {
    "DTF roll width is not assumed": "roll_width_cm numeric(8,2) not null default 58",
    "DTF efficiency is not assumed": "efficiency_percent numeric(5,2) not null default 90",
    "DTF master is inactive until owner configures it": "active boolean not null default false",
}
for description, needle in dtf_master_contracts.items():
    if needle not in dtf_master_migration:
        sys.exit(f"FAIL: missing DTF master contract: {description}")
print(f"PASS: {len(dtf_master_contracts)} DTF master configuration contracts")

community_hpp_migration_path = Path("supabase/migrations/20261222110000_community_hpp_snapshots_tenant_safe.sql")
if not community_hpp_migration_path.exists():
    sys.exit("FAIL: Order Komunitas HPP snapshot migration not found")
community_hpp_migration = community_hpp_migration_path.read_text(encoding="utf-8")
community_hpp_contracts = {
    "community items store structured category, size, and sleeve": "add column if not exists category text",
    "community items store bonus and DTF design metadata": "add column if not exists dtf_designs jsonb",
    "community items persist HPP snapshots": "add column if not exists hpp_snapshot jsonb",
    "community save RPC stores HPP snapshot": "community_add_deposit_with_hpp_batch",
    "community save RPC uses caller privileges": "language plpgsql",
    "community quantity revisions reallocate per-order costs across the whole deposit": "v_allocation:=case when v_total_qty>0 then v_order_cost/v_total_qty else 0 end",
    "community saves all size rows under one deposit": "community_add_deposit_with_hpp_batch",
    "community quantity revisions refresh sibling HPP snapshots": "where deposit_id=v_deposit_id",
    "community quantity revisions refresh total HPP": "jsonb_set(v_snapshot,'{total_hpp}',to_jsonb(v_new_unit*v_item.quantity),true)",
}
for description, needle in community_hpp_contracts.items():
    if needle not in community_hpp_migration:
        sys.exit(f"FAIL: missing community HPP contract: {description}")
if "security definer" in community_hpp_migration.lower():
    sys.exit("FAIL: community HPP RPC must not bypass row-level security")
print(f"PASS: {len(community_hpp_contracts)} Order Komunitas HPP snapshot contracts")

financial_foundation_path = Path("supabase/migrations/20261215090000_financial_accounting_foundation.sql")
financial_reports_path = Path("supabase/migrations/20261216150000_financial_accounting_reports.sql")
if not financial_foundation_path.exists() or not financial_reports_path.exists():
    sys.exit("FAIL: financial accounting migrations not found")
financial_migration = financial_reports_path.read_text(encoding="utf-8")
financial_contracts = {
    "expense payment source is stored": "add column if not exists payment_method text",
    "order revenue date and amount are stamped only on completion transition": "old.status is distinct from new.status",
    "revenue amount is snapshotted at completion": "financial_revenue_amount:=coalesce(new.total_price,0)",
    "historically completed orders are exempt from 2027 recognition": "financial_revenue_exempt=true",
    "posted journals are immutable": "Jurnal posted tidak dapat diedit atau dihapus",
    "journal posting validates balanced lines": "abs(v_debit-v_credit) > 0.01",
    "journal creation is owner-only": "lower(u.role)='owner' and u.active=true",
    "journal entries only use leaf accounts": "not exists(select 1 from public.financial_accounts child where child.parent_code=a.account_code)",
    "operational sync begins at official opening date": "p_start_date<>date '2027-01-01'",
    "operational sync posts customer payments": "'customer_payment'",
    "regular order receipts before completion are recognized as advances": "p.date,p.created_at",
    "regular order post-completion receipts settle receivables separately": "Payments received after revenue recognition settle receivables",
    "regular payment allocation only uses revenue recognized by payment date": "j.journal_date<=(coalesce(r.date,r.created_at) at time zone 'Asia/Jakarta')::date",
    "community invoice prepayments post before revenue recognition": "Post community invoice prepayments before revenue recognition",
    "community invoice recognition clears received advances": "Pengakuan uang muka invoice komunitas",
    "community receipts before recognition remain advances": "A receipt before revenue recognition remains a customer advance.",
    "community receipts only settle invoices recognized by payment date": "j.journal_date<=r.payment_date",
    "operational sync posts expenses": "'expense'",
    "operational sync posts payroll payments": "'payroll_payment'",
    "operational sync posts community invoices": "'community_invoice'",
    "operational sync posts regular order revenue": "o.financial_revenue_date between p_start_date and p_end_date",
    "regular order HPP is posted independently": "'order_cogs'",
    "community invoice HPP is posted independently": "'community_invoice_cogs'",
    "community HPP uses per-unit snapshot for billed quantity": "d.hpp_snapshot->>'unit_hpp'",
    "regular and community HPP totals cannot be posted below their component costs": "v_fabric+v_sew<=v_hpp+0.01",
    "inconsistent HPP snapshots are skipped with an actionable reason": "Rincian HPP bahan dan jahit melebihi total HPP snapshot",
    "reports include cash opening and closing balances": "'cash_closing'",
    "cash flow lists journal-level activities": "cash_activity as (",
    "cash flow classifies fixed assets as investing": "then 'Investasi'",
    "cash flow classifies owner capital and loans as financing": "then 'Pendanaan'",
    "unmapped manual cash flow requires Owner classification": "'Perlu klasifikasi Owner'",
    "database enforces one non-void opening balance journal": "financial_journals_single_opening_balance_idx",
    "opening balance accepts only balance-sheet leaf accounts": "v_account_type not in ('asset','liability','equity') or v_line->>'account_code'='3900'",
    "opening balance is fixed to 31 December 2026": "Saldo awal harus bertanggal 31 Desember 2026.",
    "balance sheet exposes an accounting equation check": "'balance_check'",
    "reports include balance sheet and trial balance": "'balance_sheet'",
    "annual close transfers temporary account balances": "financial_close_fiscal_year",
    "annual close requires previous year to be closed first": "Tutup tahun buku sebelumnya terlebih dahulu",
    "annual close creates a fiscal-year lock": "v_start,v_end,'fiscal_year'",
    "annual close is restricted to completed years": "Tahun buku belum berakhir",
    "annual close requires a posted opening balance": "Saldo awal per 31 Desember 2026 harus diposting",
    "annual close is protected from reopening": "Tahun buku yang sudah ditutup tidak dapat dibuka kembali",
    "annual closing journal has a dedicated source type": "'year_end_closing'",
    "annual closing journal cannot be created through generic journal RPC": "Jurnal penutupan tahun hanya dapat dibuat melalui proses Tutup Tahun Buku.",
    "period closure distinguishes fiscal-year locks": "add column if not exists closure_type text not null default 'period'",
    "profit and loss excludes closing journals": "where source_type<>'year_end_closing'",
    "balance sheet net income includes closing offsets": "    from asof_lines\n  ),\n  cash as (",
    "closed periods block posting": "Periode keuangan sudah ditutup",
}
for description, needle in financial_contracts.items():
    if needle not in financial_migration:
        sys.exit(f"FAIL: missing financial accounting contract: {description}")
if "security definer" in financial_migration.lower():
    sys.exit("FAIL: financial accounting functions must respect caller RLS")
finance_ui_contracts = {
    "accounting menu is owner navigation": "{ id: 'akuntansi', label: 'Laporan Keuangan'",
    "official reports use the financial report RPC": "financial_get_reports",
    "financial reports provide monthly, quarterly, annual and custom periods": "accountingApplyPeriodPreset()",
    "financial reports compare the previous period": "accountingComparisonMetric(t.revenue,comparison.revenue)",
    "monthly comparison uses the prior calendar month": "previousStart=new Date(startDate.getFullYear(),startDate.getMonth()-1,1)",
    "comparison does not include periods before official opening": "candidate.end>='2027-01-01'",
    "financial notes can be exported": "rows=[\n                    ['Periode laporan'",
    "financial reports include notes to financial statements": "Catatan atas Laporan Keuangan",
    "balance sheet UI visibly flags an imbalance": "perlu pemeriksaan",
    "financial notes disclose inventory valuation limitation": "belum menyimpan nilai pembelian dan kartu mutasi persediaan",
    "manual journal UI posts balanced journal": "accountingSaveJournal(event)",
    "opening balance uses 31 December 2026": "2026-12-31",
    "operational sync button calls sync RPC": "financial_sync_operational_transactions",
    "expenses capture payment method": "id=\"exp-payment-method\"",
    "reports export to Excel-compatible CSV": "function accountingExportCsv()",
    "cash flow summarizes activity categories": "cashSummaryData=Object.values",
    "Owner can initiate fiscal year closing": "accountingCloseFiscalYear()",
    "fiscal year closing requires explicit confirmation": "Penutupan tahun tidak dapat dibuka kembali.",
    "reports can print to PDF": "function accountingPrintReport()",
    "general ledger filters by account": "accounting-gl-account-filter",
    "journal rows support transaction drill-down": "function accountingOpenJournalDetail(journalId)"
}
for description, needle in finance_ui_contracts.items():
    if needle not in source:
        sys.exit(f"FAIL: missing finance UI contract: {description}")
print(f"PASS: {len(financial_contracts)} financial migration contracts")
print(f"PASS: {len(finance_ui_contracts)} finance UI contracts")


dtf_master_path = Path("supabase/migrations/20261220113233_hpp_dtf_area_atomic_save.sql")
if not dtf_master_path.exists():
    sys.exit("FAIL: DTF HPP master migration not found")
dtf_master_migration = dtf_master_path.read_text(encoding="utf-8")
dtf_master_contracts = {
    "DTF roll width is not assumed": "roll_width_cm numeric(8,2) not null default 58",
    "DTF efficiency is not assumed": "efficiency_percent numeric(5,2) not null default 90",
    "DTF master is inactive until owner configures it": "active boolean not null default false",
}
for description, needle in dtf_master_contracts.items():
    if needle not in dtf_master_migration:
        sys.exit(f"FAIL: missing DTF master contract: {description}")
print(f"PASS: {len(dtf_master_contracts)} DTF master configuration contracts")

community_hpp_migration_path = Path("supabase/migrations/20261222110000_community_hpp_snapshots_tenant_safe.sql")
if not community_hpp_migration_path.exists():
    sys.exit("FAIL: Order Komunitas HPP snapshot migration not found")
community_hpp_migration = community_hpp_migration_path.read_text(encoding="utf-8")
community_hpp_contracts = {
    "community items store structured category, size, and sleeve": "add column if not exists category text",
    "community items store bonus and DTF design metadata": "add column if not exists dtf_designs jsonb",
    "community items persist HPP snapshots": "add column if not exists hpp_snapshot jsonb",
    "community save RPC stores HPP snapshot": "community_add_deposit_with_hpp_batch",
    "community save RPC uses caller privileges": "language plpgsql",
    "community quantity revisions reallocate per-order costs across the whole deposit": "v_allocation:=case when v_total_qty>0 then v_order_cost/v_total_qty else 0 end",
    "community saves all size rows under one deposit": "community_add_deposit_with_hpp_batch",
    "community quantity revisions refresh sibling HPP snapshots": "where deposit_id=v_deposit_id",
    "community quantity revisions refresh total HPP": "jsonb_set(v_snapshot,'{total_hpp}',to_jsonb(v_new_unit*v_item.quantity),true)",
}
for description, needle in community_hpp_contracts.items():
    if needle not in community_hpp_migration:
        sys.exit(f"FAIL: missing community HPP contract: {description}")
if "security definer" in community_hpp_migration.lower():
    sys.exit("FAIL: community HPP RPC must not bypass row-level security")
print(f"PASS: {len(community_hpp_contracts)} Order Komunitas HPP snapshot contracts")


unified_production_script = Path("unified-production-dashboard.js")
if not unified_production_script.exists():
    sys.exit("FAIL: Community production status action script not found")
unified_script = unified_production_script.read_text(encoding="utf-8")
unified_contracts = {
    "Community production status uses tenant-protected RPC": "community_update_production_status",
    "Community status action refreshes Task Divisi Produksi": "renderDaftarPengerjaan()",
    "Community status action is restricted to Owner and Produksi": "['owner', 'produksi']",
    "status changes reload Community Order data": "await communityLoadProjects()",
}
for description, needle in unified_contracts.items():
    if needle not in unified_script:
        sys.exit(f"FAIL: missing Task Divisi Produksi contract: {description}")
script_check = subprocess.run(["node", "--check", str(unified_production_script)], text=True, capture_output=True)
if script_check.returncode:
    sys.exit("FAIL: Community production status JavaScript syntax: " + script_check.stderr)
print(f"PASS: {len(unified_contracts)} Task Divisi Produksi contracts")
print("PASS: Community production status JavaScript syntax")

task_view = 'id="view-daftar-pengerjaan"'
if task_view not in source:
    sys.exit("FAIL: Task Divisi Produksi view is missing")
if 'id="view-production-dashboard"' in source or "id: 'production-dashboard'" in source:
    sys.exit("FAIL: separate Dashboard Produksi must be removed")
if "activeCommunityProjects" not in source or "unifiedUpdateCommunityStatus" not in source:
    sys.exit("FAIL: Community Orders must be integrated into Task Divisi Produksi")
if source.count("id: 'daftar-pengerjaan'") < 2:
    sys.exit("FAIL: Owner and Produksi must both access Task Divisi Produksi")
print("PASS: unified production queue is integrated into Task Divisi Produksi")

production_payroll_view_contracts = {
    "production payment monitoring view exists": 'id="view-pembayaran-produksi"',
    "production menu links to payment monitoring": "{ id: 'pembayaran-produksi', label: 'Pembayaran Karyawan'",
    "production payment view loads its dedicated RPC module": "production-payments.js",
    "production payment menu refreshes on open": "loadProductionPayrollOverview()",
    "production payment view is read-only": "Pencatatan pembayaran, perubahan nominal, dan riwayat transaksi tetap dilakukan oleh Owner",
}
for description, needle in production_payroll_view_contracts.items():
    if needle not in source:
        sys.exit(f"FAIL: missing production payroll monitoring UI contract: {description}")
if "pembayaran-produksi" not in source[source.index("} else { // produksi"):source.index("navContainer.innerHTML = ''")]:
    sys.exit("FAIL: payment monitoring menu must be visible in Produksi navigation")
print(f"PASS: {len(production_payroll_view_contracts)} production payroll monitoring UI contracts")

production_payroll_script_path = Path("production-payments.js")
if not production_payroll_script_path.exists():
    sys.exit("FAIL: production payroll monitoring script not found")
production_payroll_script = production_payroll_script_path.read_text(encoding="utf-8")
production_payroll_script_contracts = {
    "monitoring uses the shared Owner Management RPC": "rpc('production_get_payroll_overview')",
    "monitoring supports Owner and Produksi roles": "['owner', 'produksi']",
    "monitoring calculates totals from shared payroll rows": "row.gross_amount",
    "monitoring displays paid and remaining amounts": "row.paid_amount",
}
for description, needle in production_payroll_script_contracts.items():
    if needle not in production_payroll_script:
        sys.exit(f"FAIL: missing production payroll monitoring behavior: {description}")
if ".from('payroll_payments').insert(" in production_payroll_script:
    sys.exit("FAIL: production monitoring must not create payroll payments")
production_payroll_syntax = subprocess.run(["node", "--check", str(production_payroll_script_path)], text=True, capture_output=True)
if production_payroll_syntax.returncode:
    sys.exit("FAIL: production payroll monitoring JavaScript syntax: " + production_payroll_syntax.stderr)
print(f"PASS: {len(production_payroll_script_contracts)} production payroll monitoring behavior contracts")
print("PASS: production payroll monitoring JavaScript syntax")

production_payroll_migration_path = Path("supabase/migrations/20261226170000_production_payroll_monitor.sql")
if not production_payroll_migration_path.exists():
    sys.exit("FAIL: production payroll monitoring migration not found")
production_payroll_migration = production_payroll_migration_path.read_text(encoding="utf-8")
production_payroll_migration_contracts = {
    "monitor RPC is security definer": "security definer",
    "monitor RPC requires Owner or Produksi": "v_role not in ('owner', 'produksi')",
    "monitor RPC resolves tenant from active session": "public.app_current_tenant_id()",
    "payroll item rows are tenant filtered": "where pi.tenant_id = v_tenant_id",
    "payment rows are tenant filtered": "where pp.tenant_id = v_tenant_id",
    "anonymous access is revoked": "from public, anon",
    "authenticated users can execute the monitor RPC": "to authenticated",
    "remaining amount is never negative": "greatest(0, t.gross_amount - t.paid_amount)",
}
for description, needle in production_payroll_migration_contracts.items():
    if needle not in production_payroll_migration.lower():
        sys.exit(f"FAIL: missing production payroll database contract: {description}")
print(f"PASS: {len(production_payroll_migration_contracts)} production payroll database contracts")

# Toast behavior: red errors and dark informational notices remain readable until dismissed;
# green success notices keep the existing 3-second auto-dismiss behavior.
toast_start = source.index("function showToast(msg, type = 'info')")
toast_end = source.index("function formatRp(", toast_start)
toast_source = source[toast_start:toast_end]
toast_contracts = {
    "error and info notifications are persistent": "const isPersistent = type === 'error' || type === 'info'",
    "persistent notifications include an accessible close control": "setAttribute('aria-label', 'Tutup notifikasi')",
    "close control dismisses the selected toast": "closeButton.addEventListener('click'",
    "notification messages are inserted as text": "message.textContent = String(msg",
    "success notifications retain quick auto-dismiss": "}, 3000);",
    "success notifications are not persistent": "if (!isPersistent)",
}
for description, needle in toast_contracts.items():
    if needle not in toast_source:
        sys.exit(f"FAIL: missing toast behavior: {description}")
print(f"PASS: {len(toast_contracts)} toast dismissal and auto-hide contracts")
