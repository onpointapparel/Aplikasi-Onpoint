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
    } catch (err) {
      showToast('Gagal mencatat progres: '+(err.message || 'Kesalahan sistem'),'error');
    }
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
