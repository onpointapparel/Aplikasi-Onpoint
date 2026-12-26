/* Read-only production payroll monitor. Payment transactions remain Owner Management-only. */
let productionPayrollOverview = { periods: [], rows: [] };
let productionPayrollSelectedPeriodId = '';

function productionPayrollEsc(value) {
    return String(value ?? '').replace(/[&<>"']/g, ch => ({
        '&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'
    }[ch]));
}

async function loadProductionPayrollOverview() {
    const role = String(appData?.role || '').toLowerCase();
    if (!['owner', 'produksi'].includes(role)) {
        throw new Error('Akses pemantauan pembayaran hanya tersedia untuk Owner dan Produksi.');
    }
    const body = document.getElementById('production-payroll-body');
    if (body) body.innerHTML = '<tr><td colspan="7" class="p-6 text-center text-slate-400"><i class="fa-solid fa-spinner fa-spin mr-2"></i>Memuat data pembayaran...</td></tr>';

    const { data, error } = await supabaseClient.rpc('production_get_payroll_overview');
    if (error) throw sbError(error, 'Gagal memuat rekap pembayaran karyawan produksi.');

    productionPayrollOverview = {
        periods: Array.isArray(data?.periods) ? data.periods : [],
        rows: Array.isArray(data?.rows) ? data.rows : []
    };
    const selectedStillExists = productionPayrollOverview.periods.some(p => String(p.period_id) === String(productionPayrollSelectedPeriodId));
    if (!selectedStillExists) {
        const open = productionPayrollOverview.periods.find(p => String(p.status || '').toUpperCase() === 'OPEN');
        productionPayrollSelectedPeriodId = String(open?.period_id || productionPayrollOverview.periods[0]?.period_id || '');
    }
    const select = document.getElementById('production-payroll-period');
    if (select) {
        select.innerHTML = productionPayrollOverview.periods.length
            ? productionPayrollOverview.periods.map(p => {
                const label = productionPayrollEsc(p.period_name || p.period_id);
                const state = String(p.status || '').toUpperCase() === 'OPEN' ? 'TERBUKA' : 'DITUTUP';
                return '<option value="' + productionPayrollEsc(p.period_id) + '" ' +
                    (String(p.period_id) === productionPayrollSelectedPeriodId ? 'selected' : '') + '>' +
                    label + ' · ' + state + '</option>';
            }).join('')
            : '<option value="">Belum ada periode gaji</option>';
    }
    renderProductionPayrollOverview();
}

function productionPayrollSelectPeriod(periodId) {
    productionPayrollSelectedPeriodId = String(periodId || '');
    renderProductionPayrollOverview();
}

function renderProductionPayrollOverview() {
    const body = document.getElementById('production-payroll-body');
    if (!body) return;
    const division = document.getElementById('production-payroll-division')?.value || 'ALL';
    const rows = productionPayrollOverview.rows.filter(row =>
        String(row.period_id) === productionPayrollSelectedPeriodId &&
        (division === 'ALL' || String(row.division || '').toLowerCase() === division.toLowerCase())
    );
    const total = rows.reduce((sum, row) => sum + Number(row.gross_amount || 0), 0);
    const paid = rows.reduce((sum, row) => sum + Number(row.paid_amount || 0), 0);
    const remaining = rows.reduce((sum, row) => sum + Number(row.remaining_amount || 0), 0);
    const totalEl = document.getElementById('production-payroll-total');
    const paidEl = document.getElementById('production-payroll-paid');
    const remainingEl = document.getElementById('production-payroll-remaining');
    if (totalEl) totalEl.textContent = formatRp(total);
    if (paidEl) paidEl.textContent = formatRp(paid);
    if (remainingEl) remainingEl.textContent = formatRp(remaining);

    body.innerHTML = rows.length ? rows.map(row => {
        const status = String(row.status || 'BELUM DIBAYAR').toUpperCase();
        const statusClass = status === 'LUNAS' ? 'bg-emerald-100 text-emerald-700'
            : status === 'SEBAGIAN' ? 'bg-amber-100 text-amber-700'
            : 'bg-rose-100 text-rose-700';
        return '<tr>' +
            '<td class="p-3 font-bold">' + productionPayrollEsc(row.employee_name || row.employee_id || '-') + '</td>' +
            '<td class="p-3">' + productionPayrollEsc(row.division || '-') + '</td>' +
            '<td class="p-3 text-right tabular-nums">' + Number(row.qty || 0).toLocaleString('id-ID') + ' pcs</td>' +
            '<td class="p-3 text-right font-bold whitespace-nowrap">' + formatRp(row.gross_amount) + '</td>' +
            '<td class="p-3 text-right font-bold text-emerald-700 whitespace-nowrap">' + formatRp(row.paid_amount) + '</td>' +
            '<td class="p-3 text-right font-bold text-rose-700 whitespace-nowrap">' + formatRp(row.remaining_amount) + '</td>' +
            '<td class="p-3"><span class="inline-flex px-2 py-1 rounded-full text-[9px] font-black ' + statusClass + '">' + productionPayrollEsc(status) + '</span></td>' +
            '</tr>';
    }).join('') : '<tr><td colspan="7" class="p-6 text-center text-slate-400">Belum ada data upah untuk periode dan divisi ini.</td></tr>';
}
