/* Community Order production status action used inside Task Divisi Produksi.
 * Regular and Project Orders continue using the existing Task Divisi Produksi workflow.
 * Piecework assignment completion remains separate and continues to drive payroll.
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

  const canUpdate = () => ['owner', 'produksi'].includes(
    String((typeof appData !== 'undefined' ? appData.role : '') || '').toLowerCase()
  );

  window.unifiedUpdateCommunityStatus = async function (projectId, status) {
    if (!canUpdate() || !STATUS.includes(status) || !supabaseClient) return;
    try {
      const { error } = await supabaseClient.rpc('community_update_production_status', {
        p_project_id: projectId,
        p_status: status
      });
      if (error) throw error;
      await communityLoadProjects();
      if (typeof renderDaftarPengerjaan === 'function') renderDaftarPengerjaan();
      if (typeof showToast === 'function') showToast('Status produksi Order Komunitas berhasil diperbarui.', 'success');
    } catch (error) {
      if (typeof communityLoadProjects === 'function') await communityLoadProjects();
      if (typeof renderDaftarPengerjaan === 'function') renderDaftarPengerjaan();
      if (typeof showToast === 'function') showToast('Status Order Komunitas gagal diperbarui: ' + error.message, 'error');
    }
  };
})();
