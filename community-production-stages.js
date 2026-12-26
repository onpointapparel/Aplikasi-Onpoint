/* Community Order production-stage tracker.
 * Additive UI layer; existing assignment and payroll completion flows are unchanged.
 */
(function () {
  'use strict';
  const stages = [
    ['POTONG', 'Potong Kain'],
    ['JAHIT', 'Jahit'],
    ['APLIKASI', 'Sablon / Aplikasi'],
    ['QC', 'Quality Control'],
    ['PACKING', 'Packing']
  ];
  const esc = value => typeof communityEsc === 'function'
    ? communityEsc(value)
    : String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const progressKey = (allocationId, stage) => String(allocationId) + '|' + stage;

  async function loadStageRows() {
    if (!supabaseClient) return [];
    const { data, error } = await supabaseClient
      .from('community_production_stage_progress')
      .select('progress_id,project_id,batch_id,allocation_id,stage,target_qty,completed_qty,defect_qty,status,note,updated_at');
    if (error) throw error;
    return data || [];
  }

  function getAllocationRows(project) {
    const deposits = new Map((project.deposits || []).map(d => [String(d.id), d]));
    return (project.batches || []).flatMap(batch =>
      (batch.allocations || []).map(allocation => ({
        batch, allocation, deposit: deposits.get(String(allocation.depositItemId))
      })).filter(x => x.deposit)
    );
  }

  function render(project) {
    const anchor = document.getElementById('community-work-list');
    if (!anchor || !project) return;
    let root = document.getElementById('community-stage-tracker');
    if (!root) {
      root = document.createElement('section');
      root.id = 'community-stage-tracker';
      root.className = 'mt-4 rounded-xl border border-sky-200 bg-white p-3 sm:p-4';
      anchor.insertAdjacentElement('afterend', root);
    }
    const rows = project.stageProgress || [];
    const byKey = new Map(rows.map(r => [progressKey(r.allocation_id, r.stage), r]));
    const allocations = getAllocationRows(project);
    if (!allocations.length) {
      root.innerHTML = '<h4 class="font-extrabold text-sm">Progres Tahap Produksi</h4><p class="mt-2 text-xs text-slate-500">Buat batch produksi terlebih dahulu untuk memantau progres per item.</p>';
      return;
    }
    const canReport = ['owner','produksi'].includes(String(appData?.role || '').toLowerCase());
    root.innerHTML = '<div class="flex flex-wrap items-center justify-between gap-2"><div><h4 class="font-extrabold text-sm">Progres Tahap Produksi</h4><p class="text-[10px] text-slate-500 mt-1">Progres dicatat per item batch. Barang baik diteruskan ke tahap berikutnya; cacat dicatat terpisah. Catatan ini tidak menggantikan pencatatan hasil penugasan borongan untuk perhitungan gaji.</p></div><span class="rounded-full bg-sky-50 px-2 py-1 text-[10px] font-bold text-sky-700">Potong → Jahit → Aplikasi → QC → Packing</span></div>' +
      allocations.map(({batch,allocation,deposit}) => {
        let previousGood = Number(allocation.quantity || 0);
        const stageRows = stages.map(([stage,label], index) => {
          const row = byKey.get(progressKey(allocation.id, stage));
          const target = index === 0 ? Number(allocation.quantity || 0) : previousGood;
          const good = Number(row?.completed_qty || 0);
          const defect = Number(row?.defect_qty || 0);
          const status = row?.status || 'BELUM';
          const remaining = Math.max(0, target - good - defect);
          previousGood = good;
          return '<tr class="border-t"><td class="p-2 font-semibold">'+label+'</td><td class="p-2 text-right">'+target+'</td><td class="p-2 text-right text-emerald-700 font-bold">'+good+'</td><td class="p-2 text-right text-rose-600">'+defect+'</td><td class="p-2 text-right">'+remaining+'</td><td class="p-2"><span class="rounded-full px-2 py-1 text-[9px] font-bold '+(status==='SELESAI'?'bg-emerald-50 text-emerald-700':status==='PROSES'?'bg-amber-50 text-amber-700':'bg-slate-100 text-slate-500')+'">'+status+'</span></td><td class="p-2">'+(canReport && target>0 && remaining>0 ? '<button type="button" onclick="communityReportStageProgress(\''+esc(allocation.id)+'\',\''+stage+'\','+remaining+')" class="rounded-lg bg-sky-600 px-2.5 py-1.5 text-[10px] font-bold text-white">Catat</button>' : '<span class="text-[10px] text-slate-400">-</span>')+'</td></tr>';
        }).join('');
        return '<div class="mt-3 overflow-hidden rounded-xl border border-slate-200"><div class="flex flex-wrap justify-between gap-2 bg-slate-50 px-3 py-2 text-xs"><b>'+esc(batch.code)+' · '+esc(deposit.product)+' / '+esc(deposit.size)+'</b><span>'+Number(allocation.quantity||0)+' pcs · '+esc(deposit.applicationType || 'Aplikasi belum diklasifikasi')+'</span></div><div class="overflow-x-auto"><table class="w-full min-w-[680px] text-[10px] text-left"><thead class="bg-white text-slate-500"><tr><th class="p-2">Tahap</th><th class="p-2 text-right">Target</th><th class="p-2 text-right">Baik</th><th class="p-2 text-right">Cacat</th><th class="p-2 text-right">Sisa</th><th class="p-2">Status</th><th class="p-2">Aksi</th></tr></thead><tbody>'+stageRows+'</tbody></table></div></div>';
      }).join('');
  }

  window.communityReportStageProgress = async function (allocationId, stage, remaining) {
    if (!supabaseClient) return;
    const goodInput = prompt('Jumlah pcs baik yang selesai pada tahap ini (maks. '+remaining+'):', String(remaining));
    if (goodInput === null) return;
    const good = Number(goodInput);
    if (!Number.isInteger(good) || good < 0 || good > remaining) return showToast('Jumlah barang baik tidak valid.','error');
    const defectInput = prompt('Jumlah pcs cacat pada tahap ini (maks. '+(remaining-good)+'):', '0');
    if (defectInput === null) return;
    const defects = Number(defectInput);
    if (!Number.isInteger(defects) || defects < 0 || good + defects < 1 || good + defects > remaining) {
      return showToast('Jumlah cacat tidak valid atau total melebihi sisa target.','error');
    }
    const note = prompt('Catatan tahap produksi (opsional):','') || null;
    try {
      const { error } = await supabaseClient.rpc('community_report_stage_progress', {
        p_allocation_id: allocationId, p_stage: stage,
        p_good_qty: good, p_defect_qty: defects, p_note: note
      });
      if (error) throw error;
      const { data, error: readError } = await supabaseClient
        .from('community_production_stage_progress')
        .select('progress_id,project_id,batch_id,allocation_id,stage,target_qty,completed_qty,defect_qty,status,note,updated_at');
      if (readError) throw readError;
      const project = (communityProjects || []).find(p => String(p.id) === String(communitySelectedId));
      if (project) { project.stageProgress = data || []; render(project); }
      showToast('Progres tahap produksi berhasil dicatat.','success');
      if (document.getElementById('view-production-dashboard') && !document.getElementById('view-production-dashboard').classList.contains('hidden')) {
        await window.communityRenderProductionDashboard();
      }
    } catch (err) {
      showToast('Gagal mencatat progres: '+(err.message || 'Kesalahan sistem'),'error');
    }
  };

  window.communityRenderProductionDashboard = async function () {
    const container = document.getElementById('production-stage-dashboard-list');
    if (!container) return;
    container.innerHTML = '<div class="rounded-2xl border border-slate-200 bg-white p-8 text-center text-sm text-slate-400"><i class="fa-solid fa-spinner fa-spin mr-2"></i>Memuat antrean produksi...</div>';
    if (typeof communityLoadProjects !== 'function') {
      container.innerHTML = '<div class="rounded-2xl border border-amber-200 bg-amber-50 p-5 text-sm text-amber-800">Modul Order Komunitas belum siap. Muat ulang halaman.</div>';
      return;
    }
    await communityLoadProjects();
    const rows = await loadStageRows();
    (communityProjects || []).forEach(project => {
      project.stageProgress = rows.filter(row => String(row.project_id) === String(project.id));
    });
    const activeProjects = (communityProjects || []).filter(project => (project.batches || []).some(batch => (batch.allocations || []).length));
    const allocations = activeProjects.flatMap(project => getAllocationRows(project));
    const pending = allocations.filter(({batch,allocation,deposit}) => {
      const progress = (rows || []).filter(row => String(row.allocation_id) === String(allocation.id));
      const last = progress.find(row => row.stage === 'PACKING');
      return !last || last.status !== 'SELESAI';
    }).length;
    const projectCount = document.getElementById('production-dashboard-project-count');
    const allocationCount = document.getElementById('production-dashboard-allocation-count');
    const pendingCount = document.getElementById('production-dashboard-pending-count');
    if (projectCount) projectCount.textContent = activeProjects.length.toLocaleString('id-ID');
    if (allocationCount) allocationCount.textContent = allocations.length.toLocaleString('id-ID');
    if (pendingCount) pendingCount.textContent = pending.toLocaleString('id-ID');
    if (!allocations.length) {
      container.innerHTML = '<div class="rounded-2xl border border-slate-200 bg-white p-8 text-center"><i class="fa-solid fa-box-open text-3xl text-slate-300"></i><p class="mt-3 text-sm font-bold text-slate-700">Belum ada batch produksi aktif</p><p class="mt-1 text-xs text-slate-500">Setelah item Order Komunitas dimasukkan ke batch, progresnya akan tampil di sini.</p></div>';
      return;
    }
    const canReport = ['owner','produksi'].includes(String(appData?.role || '').toLowerCase());
    container.innerHTML = activeProjects.map(project => {
      const projectAllocations = getAllocationRows(project);
      if (!projectAllocations.length) return '';
      const totalQty = projectAllocations.reduce((sum,item) => sum + Number(item.allocation.quantity || 0),0);
      return '<article class="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm">' +
        '<div class="flex flex-wrap items-center justify-between gap-3 border-b border-slate-100 bg-slate-50 px-4 py-4 sm:px-5">' +
          '<div class="min-w-0"><div class="text-[10px] font-extrabold uppercase tracking-wider text-sky-700">'+esc(project.code)+'</div><h3 class="mt-1 truncate text-base font-extrabold text-slate-900">'+esc(project.name)+'</h3><p class="mt-1 text-xs text-slate-500">'+esc(project.customer)+' · Deadline: '+esc(project.deadline || '-')+'</p></div>' +
          '<div class="rounded-xl bg-white px-3 py-2 text-right"><div class="text-[9px] font-bold uppercase text-slate-400">Total batch</div><div class="text-lg font-black text-slate-900">'+totalQty.toLocaleString('id-ID')+' pcs</div></div>' +
        '</div>' +
        '<div class="space-y-4 p-3 sm:p-5">' + projectAllocations.map(({batch,allocation,deposit}) => {
          let previousGood = Number(allocation.quantity || 0);
          const stageRows = stages.map(([stage,label], index) => {
            const row = (project.stageProgress || []).find(item => String(item.allocation_id) === String(allocation.id) && item.stage === stage);
            const target = index === 0 ? Number(allocation.quantity || 0) : previousGood;
            const good = Number(row?.completed_qty || 0);
            const defect = Number(row?.defect_qty || 0);
            const remaining = Math.max(0,target-good-defect);
            const status = row?.status || 'BELUM';
            previousGood = good;
            const badgeClass = status === 'SELESAI' ? 'bg-emerald-50 text-emerald-700' : status === 'PROSES' ? 'bg-amber-50 text-amber-700' : 'bg-slate-100 text-slate-500';
            return '<tr class="border-t border-slate-100"><td class="p-2.5 font-semibold text-slate-700">'+label+'</td><td class="p-2.5 text-right tabular-nums">'+target+'</td><td class="p-2.5 text-right font-bold text-emerald-700 tabular-nums">'+good+'</td><td class="p-2.5 text-right text-rose-600 tabular-nums">'+defect+'</td><td class="p-2.5 text-right font-semibold tabular-nums">'+remaining+'</td><td class="p-2.5"><span class="rounded-full px-2 py-1 text-[9px] font-bold '+badgeClass+'">'+status+'</span></td><td class="p-2.5">'+(canReport && target>0 && remaining>0 ? '<button type="button" onclick="communityReportStageProgress(\''+esc(allocation.id)+'\',\''+stage+'\','+remaining+')" class="rounded-lg bg-sky-600 px-3 py-2 text-[10px] font-extrabold text-white hover:bg-sky-700">Catat Progres</button>' : '<span class="text-[10px] text-slate-400">-</span>')+'</td></tr>';
          }).join('');
          return '<section class="overflow-hidden rounded-xl border border-slate-200"><div class="flex flex-wrap items-center justify-between gap-2 bg-white px-3 py-3"><div><div class="text-xs font-extrabold text-slate-800">'+esc(batch.code)+' · '+esc(deposit.product)+' / '+esc(deposit.size)+'</div><div class="mt-1 text-[10px] text-slate-500">'+esc(deposit.fabric)+' · '+esc(deposit.applicationType || 'Aplikasi belum diklasifikasi')+'</div></div><span class="rounded-lg bg-slate-100 px-2.5 py-1.5 text-[10px] font-bold text-slate-600">'+Number(allocation.quantity||0)+' pcs</span></div><div class="overflow-x-auto"><table class="w-full min-w-[760px] text-left text-[10px]"><thead class="bg-slate-50 text-slate-500"><tr><th class="p-2.5">Tahap</th><th class="p-2.5 text-right">Target</th><th class="p-2.5 text-right">Baik</th><th class="p-2.5 text-right">Cacat</th><th class="p-2.5 text-right">Sisa</th><th class="p-2.5">Status</th><th class="p-2.5">Aksi</th></tr></thead><tbody>'+stageRows+'</tbody></table></div></section>';
        }).join('') + '</div></article>';
    }).join('');
  };

  function install() {
    if (typeof communityLoadProjects !== 'function' || typeof communityOpenProject !== 'function') return false;
    if (communityLoadProjects.__stageWrapped) return true;
    const originalLoad = communityLoadProjects;
    communityLoadProjects = async function () {
      await originalLoad.apply(this, arguments);
      try {
        const rows = await loadStageRows();
        (communityProjects || []).forEach(p => {
          p.stageProgress = rows.filter(r => String(r.project_id) === String(p.id));
        });
        const selected = (communityProjects || []).find(p => String(p.id) === String(communitySelectedId));
        if (selected) render(selected);
      } catch (err) {
        console.warn('Progres tahap komunitas belum tersedia:', err);
      }
    };
    communityLoadProjects.__stageWrapped = true;
    const originalOpen = communityOpenProject;
    communityOpenProject = function () {
      const result = originalOpen.apply(this, arguments);
      const project = (communityProjects || []).find(p => String(p.id) === String(arguments[0]));
      if (project) render(project);
      return result;
    };
    return true;
  }

  if (!install()) {
    let attempts = 0;
    const timer = setInterval(() => {
      attempts += 1;
      if (install() || attempts > 40) clearInterval(timer);
    }, 250);
  }
})();
