/* Unified production queue for Regular, Project, and Community Orders.
 * Keeps existing order status updates and piecework payroll flows intact.
 */
(function () {
  'use strict';

  const STATUS = [
    'Antrian',
    'Potong Kain',
    'Sablon / Bordir',
    'Proses Jahit',
    'QC & Packing',
    'Selesai / Lunas'
  ];
  const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({
    '&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'
  }[c]));
  const role = () => String((typeof appData !== 'undefined' ? appData.role : '') || '').toLowerCase();
  const canUpdate = () => ['owner','produksi'].includes(role());
  const qtyOf = order => Number(order.totalQty || (order.sizes || []).reduce((n, row) => n + Number(row.qty || 0), 0) || 0);
  const statusOptions = current => STATUS.map(status =>
    '<option value="' + esc(status) + '"' + (status === current ? ' selected' : '') + '>' + esc(status) + '</option>'
  ).join('');
  const statusTone = status => status === 'Selesai / Lunas'
    ? 'bg-emerald-50 text-emerald-700'
    : status === 'Antrian' ? 'bg-sky-50 text-sky-700' : 'bg-amber-50 text-amber-700';

  function renderUnifiedQueue() {
    const container = document.getElementById('production-stage-dashboard-list');
    if (!container) return;
    const orders = typeof appData !== 'undefined' && Array.isArray(appData.orders) ? appData.orders : [];
    const community = (typeof communityProjects !== 'undefined' && Array.isArray(communityProjects) ? communityProjects : []);
    const regularRows = orders.filter(order => String(order.status || '') !== 'Desain Pending').map(order => {
      const type = String(order.orderType || order.order_type || '').toUpperCase();
      return {
        key: 'order:' + order.id,
        id: order.id,
        name: order.customer || 'Pelanggan',
        detail: [order.kain, order.sablon].filter(Boolean).join(' · '),
        qty: qtyOf(order),
        deadline: order.deadline || '-',
        status: order.status || 'Antrian',
        kind: type === 'PROJECT' ? 'Project Order' : 'Order Reguler',
        action: canUpdate()
          ? '<select aria-label="Status produksi ' + esc(order.id) + '" onchange="unifiedUpdateRegularStatus(\'' + esc(order.id) + '\',this.value)" class="w-full sm:w-52 rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-700">' + statusOptions(order.status || 'Antrian') + '</select>'
          : '<span class="text-xs text-slate-500">Lihat status</span>'
      };
    });
    const communityRows = community.filter(project => project.statusCode !== 'CLOSED').map(project => {
      const qty = (project.deposits || []).reduce((n, item) => n + Number(item.qty || 0), 0);
      const itemSummary = (project.deposits || []).slice(0, 3).map(item =>
        [item.product, item.size, Number(item.qty || 0) + ' pcs'].filter(Boolean).join(' · ')
      ).join(' | ');
      return {
        key: 'community:' + project.id,
        id: project.code,
        name: project.name + ' — ' + project.customer,
        detail: itemSummary || 'Belum ada rincian barang',
        qty,
        deadline: project.deadline || '-',
        status: project.productionStatus || 'Antrian',
        kind: 'Order Komunitas',
        action: canUpdate()
          ? '<select aria-label="Status produksi ' + esc(project.code) + '" onchange="unifiedUpdateCommunityStatus(\'' + esc(project.id) + '\',this.value)" class="w-full sm:w-52 rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-700">' + statusOptions(project.productionStatus || 'Antrian') + '</select>'
          : '<span class="text-xs text-slate-500">Lihat status</span>'
      };
    });
    const rows = [...regularRows, ...communityRows].filter(row => row.status !== 'Selesai / Lunas');
    const totalQty = rows.reduce((n, row) => n + row.qty, 0);
    const activeCount = rows.length;
    const pendingCount = rows.filter(row => row.status === 'Antrian').length;
    const projectCount = document.getElementById('production-dashboard-project-count');
    const allocationCount = document.getElementById('production-dashboard-allocation-count');
    const pendingCountEl = document.getElementById('production-dashboard-pending-count');
    if (projectCount) projectCount.textContent = activeCount.toLocaleString('id-ID');
    if (allocationCount) allocationCount.textContent = totalQty.toLocaleString('id-ID') + ' pcs';
    if (pendingCountEl) pendingCountEl.textContent = pendingCount.toLocaleString('id-ID');

    if (!rows.length) {
      container.innerHTML = '<div class="rounded-2xl border border-slate-200 bg-white p-8 text-center"><i class="fa-solid fa-circle-check text-3xl text-emerald-500"></i><p class="mt-3 text-sm font-bold text-slate-700">Semua pesanan produksi sudah selesai</p><p class="mt-1 text-xs text-slate-500">Pesanan baru akan muncul otomatis di antrean ini.</p></div>';
      return;
    }
    container.innerHTML = '<div class="overflow-hidden rounded-2xl border border-slate-200 bg-white"><div class="border-b border-slate-100 px-4 py-3"><h3 class="text-sm font-extrabold text-slate-800">Antrean Produksi Terpadu</h3><p class="mt-1 text-xs text-slate-500">Satu alur status untuk semua jenis pesanan. Pembagian pekerja dan Catat Hasil tetap menggunakan modul upah yang sudah ada.</p></div><div class="divide-y divide-slate-100">' +
      rows.map(row => '<article class="grid grid-cols-1 gap-3 p-4 md:grid-cols-[minmax(0,1fr)_220px] md:items-center"><div class="min-w-0"><div class="flex flex-wrap items-center gap-2"><span class="text-xs font-black text-slate-900">' + esc(row.id) + '</span><span class="rounded-full px-2 py-1 text-[9px] font-extrabold ' + statusTone(row.status) + '">' + esc(row.status) + '</span><span class="rounded-full bg-slate-100 px-2 py-1 text-[9px] font-bold text-slate-600">' + esc(row.kind) + '</span></div><h4 class="mt-1 truncate text-sm font-bold text-slate-800">' + esc(row.name) + '</h4><p class="mt-1 text-xs text-slate-500">' + esc(row.detail) + '</p><p class="mt-1 text-[10px] text-slate-400">' + row.qty.toLocaleString('id-ID') + ' pcs · Deadline: ' + esc(row.deadline) + '</p></div><div>' + row.action + '</div></article>').join('') +
      '</div></div>';
  }

  window.unifiedUpdateRegularStatus = async function (orderId, status) {
    if (!canUpdate() || !STATUS.includes(status)) return;
    try {
      await updateOrderStatus(orderId, status);
      renderUnifiedQueue();
    } catch (error) {
      if (typeof showToast === 'function') window.showToast('Status order gagal diperbarui: ' + error.message, 'error');
    }
  };

  window.unifiedUpdateCommunityStatus = async function (projectId, status) {
    if (!canUpdate() || !STATUS.includes(status) || !supabaseClient) return;
    try {
      const { error } = await supabaseClient.rpc('community_update_production_status', {
        p_project_id: projectId,
        p_status: status
      });
      if (error) throw error;
      await communityLoadProjects();
      renderUnifiedQueue();
      if (typeof window.showToast === 'function') window.showToast('Status produksi Order Komunitas berhasil diperbarui.', 'success');
    } catch (error) {
      if (typeof window.showToast === 'function') window.showToast('Status Order Komunitas gagal diperbarui: ' + error.message, 'error');
      await window.communityLoadProjects().catch(() => {});
      renderUnifiedQueue();
    }
  };

  const previousRender = window.communityRenderProductionDashboard;
  window.communityRenderProductionDashboard = async function () {
    const container = document.getElementById('production-stage-dashboard-list');
    if (!container) return;
    container.innerHTML = '<div class="rounded-2xl border border-slate-200 bg-white p-8 text-center text-sm text-slate-400"><i class="fa-solid fa-spinner fa-spin mr-2"></i>Memuat antrean seluruh pesanan...</div>';
    try {
      if (typeof window.communityLoadProjects === 'function') await window.communityLoadProjects();
      renderUnifiedQueue();
    } catch (error) {
      if (typeof previousRender === 'function') await previousRender();
      else container.innerHTML = '<div class="rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-700">Antrean produksi gagal dimuat: ' + esc(error.message) + '</div>';
    }
  };
})();
