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
    "missing sewing rate table explains required database migration": "Tabel Master Tarif belum tersedia di database. Skema Project Order perlu dimigrasikan terlebih dahulu.",
    "sewing component insert sends paid and bonus quantities": "paid_qty:paid,bonus_qty:bonus",
}
save_start = source.index("async function handleSaveProjectSewingComponent")
save_end = source.index("function openProjectSewingAssignmentModal", save_start)
sewing_component_insert = source[save_start:save_end]
if "sewing_target_qty:" in sewing_component_insert:
    sys.exit("FAIL: generated sewing_target_qty must not be included in INSERT payload")

for description, needle in required_project_order_contracts.items():
    if needle not in source:
        sys.exit(f"FAIL: missing Project Order integration contract: {description}")
print(f"PASS: {len(required_project_order_contracts)} Project Order integration contracts")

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
