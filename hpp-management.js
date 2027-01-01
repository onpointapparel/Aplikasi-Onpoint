/* ONPOINT HPP V1 — master data and size-based preview */
(() => {
  const $ = (id) => document.getElementById(id);
  const money = (n) => (typeof formatRp === 'function' ? formatRp(Number(n || 0)) : 'Rp ' + Number(n || 0).toLocaleString('id-ID'));
  const esc = (v) => String(v ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  let materials = [], consumptions = [], rules = [], stocks = [], dtfMaster = null;
  const appTypes = ['Sablon DTF','Sablon Plastisol','Jersey','Bordir'];
  const sizes = ['XS','S','M','L','XL','XXL','3XL','4XL'];
  const components = [
    ['jahit','Potong + Jahit'],['aplikasi','Sablon / Aplikasi'],
    ['bahan_tambahan','Bahan Tambahan'],['overhead','Overhead'],['finishing','Finishing'],['aksesoris','Aksesori']
  ];
  const materialGroups = [
    ['cotton','Cotton'],['poliester','Poliester'],['jersey','Jersey']
  ];
  const normalizeMaterialGroup = (raw) => {
    const value = String(raw || '').toLowerCase();
    if (/polyester|poliester|(^|[^a-z])pe([^a-z]|$)/.test(value)) return 'poliester';
    if (/jersey|dry\s*-?\s*fit|drifit/.test(value)) return 'jersey';
    if (/cotton|katun|combed|carded/.test(value)) return 'cotton';
    return '';
  };
  const materialLabel = (value) => materialGroups.find(x => x[0] === value)?.[1] || value || 'Semua bahan';
  const masterMaterialLabel = (value) => ({
    cotton: 'Cotton', polyester: 'Poliester', jersey: 'Jersey', other: 'Lainnya'
  }[String(value || '').toLowerCase()] || value || 'Belum diatur');
  function ownerOnly() {
    if (String(appData?.role || '').toLowerCase() !== 'owner') {
      showToast('Menu HPP hanya dapat diakses Owner.','error'); return false;
    }
    return true;
  }
  function status(msg, error=false) {
    const el=$('hpp-status');
    if(el){el.textContent=msg;el.className='text-xs '+(error?'text-rose-600':'text-emerald-700');}
  }
  async function load() {
    if(!ownerOnly()) return;
    status('Memuat konfigurasi HPP...');
    const [m,c,r,d,st] = await Promise.all([
      supabaseClient.from('hpp_material_rates').select('*').order('material_name'),
      supabaseClient.from('hpp_size_consumption').select('*, hpp_material_rates(material_name,price_per_kg,waste_percent)').order('category').order('size'),
      supabaseClient.from('hpp_cost_rules').select('*').order('cost_component').order('application_type'),
      supabaseClient.from('hpp_dtf_master').select('*').maybeSingle(),
      supabaseClient.from('stock').select('stock_id,name,type,qty,unit,average_unit_cost').order('name')
    ]);
    const err = m.error || c.error || r.error || d.error || st.error;
    if(err) throw err;
    materials=m.data||[]; consumptions=c.data||[]; rules=r.data||[]; dtfMaster=d.data||null; stocks=st.data||[];
    render();
    status('Konfigurasi HPP berhasil dimuat.');
  }
  function render() {
    if(!$('hpp-material-rows')) return;
    $('hpp-material-rows').innerHTML = materials.map(m => {
      const selectedStock=stocks.find(x=>String(x.stock_id)===String(m.stock_id));
      const stockOptions='<option value="">Belum dipetakan</option>'+stocks.map(x=>
        `<option value="${esc(x.stock_id)}" ${String(x.stock_id)===String(m.stock_id)?'selected':''}>${esc(x.name)} · ${esc(x.stock_id)} · ${Number(x.qty||0)} ${esc(x.unit)} · ${money(x.average_unit_cost)} / unit</option>`
      ).join('');
      const stockLabel=selectedStock
        ? `${esc(selectedStock.name)} (${esc(selectedStock.stock_id)}) · ${Number(selectedStock.average_unit_cost||0)>0?'Biaya tersedia':'Biaya rata-rata Rp0'}`
        : 'Belum terhubung ke item stok';
      return `<tr class="border-t"><td class="p-2 font-semibold">${esc(m.material_name)}</td><td class="p-2">${esc(masterMaterialLabel(m.material_group))}</td><td class="p-2 text-right">${money(m.price_per_kg)}</td><td class="p-2 text-right">${Number(m.waste_percent||0)}%</td><td class="p-2">${m.active?'Aktif':'Nonaktif'}</td><td class="p-2 min-w-64"><select class="w-full border rounded p-1.5 text-xs" ${m.active?'':'disabled'} onchange="hppMapMaterial('${m.material_id}',this.value)">${stockOptions}</select><div class="mt-1 text-[10px] ${selectedStock&&Number(selectedStock.average_unit_cost)>0?'text-emerald-700':'text-amber-700'}">${stockLabel}</div></td><td class="p-2 text-right"><div class="flex flex-wrap justify-end gap-2"><button class="text-sky-700 font-bold" onclick="hppEditMaterial('${m.material_id}')">Edit</button><button class="text-slate-700 font-bold" onclick="hppToggleMaterial('${m.material_id}',${!m.active})">${m.active?'Nonaktifkan':'Aktifkan'}</button><button class="text-rose-600 font-bold" onclick="hppDeleteMaterial('${m.material_id}')">Hapus</button></div></td></tr>`;
    }).join('') || '<tr><td colspan="7" class="p-3 text-center text-slate-400">Belum ada bahan. Tambahkan harga kain per kg.</td></tr>';
    const opts = materials.filter(m=>m.active).map(m=>`<option value="${m.material_id}">${esc(m.material_name)} — ${money(m.price_per_kg)}/kg</option>`).join('');
    ['hpp-cons-material','hpp-preview-material'].forEach(id=>{if($(id)) $(id).innerHTML=opts || '<option value="">Tambahkan bahan terlebih dahulu</option>';});
    $('hpp-consumption-rows').innerHTML = consumptions.map(c=>`
      <tr class="border-t"><td class="p-2">${esc(c.hpp_material_rates?.material_name || materials.find(m=>m.material_id===c.material_id)?.material_name || '-')}</td><td class="p-2">${esc(c.category)}</td><td class="p-2">${esc(c.size)}</td><td class="p-2">${esc(c.sleeve)}</td><td class="p-2 text-right">${Number(c.kg_per_piece).toFixed(5)} kg</td><td class="p-2 text-right"><button class="text-rose-600 font-bold" onclick="hppDeleteConsumption('${c.consumption_id}')">Hapus</button></td></tr>`).join('') || '<tr><td colspan="6" class="p-3 text-center text-slate-400">Belum ada data konsumsi ukuran.</td></tr>';
    $('hpp-rule-rows').innerHTML = rules.map(r=>{
      const scope = [
        r.material_group ? 'Bahan: '+materialLabel(r.material_group) : '',
        r.category,r.size,r.sleeve
      ].filter(Boolean).join(' / ') || 'Semua ukuran';
      const title = r.cost_label || r.application_type || 'Semua';
      const basis = r.rate_basis==='per_order'?'order':r.rate_basis==='per_kg'?'kg':'pcs';
      const componentLabel = r.cost_component==='jahit'?'Potong + Jahit':r.cost_component==='bahan_tambahan'?'Bahan Tambahan':r.cost_component;
      return `<tr class="border-t"><td class="p-2">${esc(title)}</td><td class="p-2">${esc(componentLabel)}</td><td class="p-2">${esc(scope)}</td><td class="p-2 text-right">${money(r.rate_amount)} / ${basis}</td><td class="p-2 text-right"><button class="text-rose-600 font-bold" onclick="hppDeleteRule('${r.cost_rule_id}')">Hapus</button></td></tr>`;
    }).join('') || '<tr><td colspan="5" class="p-3 text-center text-slate-400">Belum ada tarif biaya produksi.</td></tr>';
    $('hpp-cons-material').value=materials.find(m=>m.active)?.material_id || '';
    $('hpp-preview-material').value=materials.find(m=>m.active)?.material_id || '';
    if($('hpp-dtf-price')) $('hpp-dtf-price').value=Number(dtfMaster?.price_per_meter ?? 28000);
    if($('hpp-dtf-width')) $('hpp-dtf-width').value=dtfMaster?.roll_width_cm ?? '';
    if($('hpp-dtf-efficiency')) $('hpp-dtf-efficiency').value=Number(dtfMaster?.efficiency_percent ?? 100);
    updateDtfMasterPreview();
    preview();
  }
  function setMaterialFormMode(editing) {
    const submit=$('hpp-material-submit');
    const cancel=$('hpp-material-cancel');
    if(submit) {
      submit.textContent=editing?'Simpan Perubahan':'Simpan Bahan';
      submit.classList.toggle('col-span-2',!editing);
    }
    if(cancel) cancel.classList.toggle('hidden',!editing);
  }
  function resetMaterialForm() {
    $('hpp-material-form')?.reset();
    if($('hpp-material-id')) $('hpp-material-id').value='';
    setMaterialFormMode(false);
  }
  function editMaterial(id) {
    if(!ownerOnly()) return;
    const material=materials.find(m=>String(m.material_id)===String(id));
    if(!material) return status('Bahan tidak ditemukan. Muat ulang Master Harga Bahan.',true);
    $('hpp-material-id').value=material.material_id;
    $('hpp-material-name').value=material.material_name||'';
    $('hpp-material-group').value=material.material_group||'other';
    $('hpp-material-price').value=Number(material.price_per_kg||0);
    $('hpp-material-waste').value=Number(material.waste_percent||0);
    setMaterialFormMode(true);
    status('Mode edit: perbarui data bahan, lalu pilih Simpan Perubahan. Snapshot order lama tidak akan diubah.');
    $('hpp-material-form')?.scrollIntoView({behavior:'smooth',block:'center'});
    $('hpp-material-name')?.focus({preventScroll:true});
  }
  function cancelMaterialEdit() {
    resetMaterialForm();
    status('Edit bahan dibatalkan. Form siap untuk menambahkan bahan baru.');
  }
  async function addMaterial(e) {
    e.preventDefault(); if(!ownerOnly()) return;
    const editingId=String($('hpp-material-id')?.value||'').trim();
    const data={
      material_name:$('hpp-material-name').value.trim(),
      material_group:$('hpp-material-group').value,
      price_per_kg:Number($('hpp-material-price').value||0),
      waste_percent:Number($('hpp-material-waste').value||0),
      updated_at:new Date().toISOString()
    };
    if(!data.material_name) return status('Nama bahan wajib diisi.',true);
    if(!Number.isFinite(data.price_per_kg)||data.price_per_kg<0) return status('Harga bahan harus berupa angka nol atau lebih.',true);
    if(!Number.isFinite(data.waste_percent)||data.waste_percent<0||data.waste_percent>100) return status('Waste harus berada di antara 0 sampai 100 persen.',true);

    if(editingId) {
      const current=materials.find(m=>String(m.material_id)===editingId);
      if(!current) return status('Bahan yang akan diedit tidak ditemukan. Muat ulang Master Harga Bahan.',true);
      const changes=[];
      if(current.material_name!==data.material_name) changes.push('Nama: '+current.material_name+' → '+data.material_name);
      if(current.material_group!==data.material_group) changes.push('Kelompok: '+masterMaterialLabel(current.material_group)+' → '+masterMaterialLabel(data.material_group));
      if(Number(current.price_per_kg)!==data.price_per_kg) changes.push('Harga/kg: '+money(current.price_per_kg)+' → '+money(data.price_per_kg));
      if(Number(current.waste_percent||0)!==data.waste_percent) changes.push('Waste: '+Number(current.waste_percent||0)+'% → '+data.waste_percent+'%');
      if(!changes.length) {
        resetMaterialForm();
        status('Tidak ada perubahan pada bahan.');
        return;
      }
      const message=[
        'Simpan perubahan bahan "'+current.material_name+'"?',
        '',
        ...changes,
        '',
        'Perubahan ini digunakan untuk perhitungan HPP berikutnya.',
        'Order lama tetap mempertahankan nama bahan, kelompok, harga/kg, waste, dan snapshot HPP yang sudah tersimpan.',
        '',
        'Lanjutkan?'
      ].join('\\n');
      if(!confirm(message)) {
        status('Perubahan bahan dibatalkan.');
        return;
      }
      const {error}=await supabaseClient.from('hpp_material_rates').update(data).eq('material_id',editingId);
      if(error) throw error;
      resetMaterialForm();
      await load();
      status('Master bahan berhasil diperbarui. Snapshot order lama tetap tidak berubah.');
      return;
    }

    const {error}=await supabaseClient.from('hpp_material_rates').insert(data);
    if(error) throw error;
    resetMaterialForm();
    await load();
    status('Bahan baru berhasil ditambahkan.');
  }
  async function mapMaterial(id, stockId) {
    if(!ownerOnly()) return;
    if(!stockId) { status('Pemetaan tidak dapat dikosongkan dari pilihan ini. Gunakan prosedur koreksi yang aman.',true); await load(); return; }
    const stock=stocks.find(x=>String(x.stock_id)===String(stockId));
    if(!stock) { status('Item stok tidak ditemukan. Muat ulang daftar stok.',true); await load(); return; }
    const material=materials.find(m=>String(m.material_id)===String(id));
    if(!confirm('Hubungkan Master HPP ke item stok berikut?\n\nMaster HPP: '+(material?.material_name||id)+'\nItem stok: '+stock.name+' ('+stock.stock_id+')\nSatuan: '+stock.unit+'\nSaldo: '+Number(stock.qty||0)+' '+stock.unit+'\nBiaya rata-rata: '+money(stock.average_unit_cost)+'\n\nPemetaan menjadi acuan pemakaian stok saat produksi.')) { await load(); return; }
    const {data,error}=await supabaseClient.rpc('hpp_material_link_stock',{p_material_id:id,p_stock_id:stockId});
    if(error) { await load(); throw error; }
    const result=Array.isArray(data)?data[0]:(data||{});
    await load();
    status('Pemetaan tersimpan: '+(result.material_name||'Master HPP')+' → '+(result.stock_name||stock.name)+' ('+stock.stock_id+').');
  }
  async function addConsumption(e) {
    e.preventDefault(); if(!ownerOnly()) return;
    const data={product_group:'Kaos',material_id:$('hpp-cons-material').value,category:$('hpp-cons-category').value,size:$('hpp-cons-size').value,sleeve:$('hpp-cons-sleeve').value,kg_per_piece:Number($('hpp-cons-kg').value||0),updated_at:new Date().toISOString()};
    if(!data.material_id || data.kg_per_piece<=0) return status('Pilih bahan dan masukkan konsumsi kg per pcs lebih dari nol.',true);
    const {error}=await supabaseClient.from('hpp_size_consumption').upsert(data,{onConflict:'product_group,material_id,category,size,sleeve'});
    if(error) throw error;
    $('hpp-cons-kg').value=''; await load();
  }
  async function addRule(e) {
    e.preventDefault(); if(!ownerOnly()) return;
    const component=$('hpp-rule-component').value;
    const isExtra=component==='bahan_tambahan';
    const costLabel=isExtra?$('hpp-rule-extra-label').value.trim():null;
    const rateBasis=isExtra?$('hpp-rule-extra-basis').value:'per_piece';
    const materialGroup=component==='jahit' ? $('hpp-rule-material').value : null;
    const data={
      product_group:'Kaos',
      cost_label:costLabel,
      application_type:component==='aplikasi' && $('hpp-rule-app').value!=='*' ? $('hpp-rule-app').value : null,
      cost_component:component,
      material_group:materialGroup,
      category:(component==='jahit'||isExtra)?null:($('hpp-rule-category').value||null),
      size:(component==='jahit'||isExtra)?null:($('hpp-rule-size').value||null),
      sleeve:(component==='jahit'||isExtra)?null:($('hpp-rule-sleeve').value||null),
      rate_basis:rateBasis,
      rate_amount:Number($('hpp-rule-amount').value||0),
      notes:$('hpp-rule-notes').value.trim(),
      updated_at:new Date().toISOString()
    };
    if(!Number.isFinite(data.rate_amount) || data.rate_amount<0) return status('Tarif tidak boleh negatif.',true);
    if(component==='jahit' && !materialGroup) return status('Pilih bahan untuk menetapkan tarif jahit.',true);
    if(isExtra && !costLabel) return status('Nama bahan tambahan wajib diisi.',true);
    if(isExtra && !['per_piece','per_order'].includes(rateBasis)) return status('Pilih dasar hitung bahan tambahan.',true);
    const existing=rules.find(r=>r.active &&
      r.product_group===data.product_group &&
      r.cost_component===data.cost_component &&
      (r.cost_label||null)===data.cost_label &&
      (r.rate_basis||'per_piece')===data.rate_basis &&
      (r.application_type||null)===data.application_type &&
      (r.material_group||null)===data.material_group &&
      (r.category||null)===data.category &&
      (r.size||null)===data.size &&
      (r.sleeve||null)===data.sleeve);
    const query=existing
      ?supabaseClient.from('hpp_cost_rules').update({...data,updated_at:new Date().toISOString()}).eq('cost_rule_id',existing.cost_rule_id)
      :supabaseClient.from('hpp_cost_rules').insert(data);
    const {error}=await query;
    if(error) throw error;
    $('hpp-rule-amount').value='';
    $('hpp-rule-notes').value='';
    if(isExtra) $('hpp-rule-extra-label').value='';
    refreshRuleForm();
    await load();
  }
  function refreshRuleForm() {
    const component=$('hpp-rule-component')?.value;
    const isExtra=component==='bahan_tambahan';
    const isSewing=component==='jahit';
    const isApplication=component==='aplikasi';
    const extraWrap=$('hpp-rule-extra-wrap');
    const extraLabel=$('hpp-rule-extra-label');
    const extraBasis=$('hpp-rule-extra-basis');
    const materialWrap=$('hpp-rule-material-wrap');
    const materialSelect=$('hpp-rule-material');
    const appWrap=$('hpp-rule-app-wrap');
    const specificityWrap=$('hpp-rule-specificity-wrap');
    const amount=$('hpp-rule-amount');
    if(extraWrap) extraWrap.classList.toggle('hidden',!isExtra);
    if(extraLabel) extraLabel.required=isExtra;
    if(extraBasis) extraBasis.required=isExtra;
    if(materialWrap) materialWrap.classList.toggle('hidden',!isSewing);
    if(materialSelect) materialSelect.required=isSewing;
    if(appWrap) appWrap.classList.toggle('hidden',!isApplication);
    if(specificityWrap) specificityWrap.classList.toggle('hidden',isSewing||isExtra);
    if(amount) {
      amount.placeholder=isExtra && extraBasis?.value==='per_order'
        ?'Tarif / order (Rp)'
        :'Tarif / pcs (Rp)';
    }
  }
  async function toggleMaterial(id,active) {
    if(!ownerOnly()) return;
    const {error}=await supabaseClient.from('hpp_material_rates').update({active,updated_at:new Date().toISOString()}).eq('material_id',id);
    if(error) throw error; await load();
  }
  async function deleteMaterial(id) {
    if(!ownerOnly()) return;
    const material=materials.find(m=>String(m.material_id)===String(id));
    if(!material) return status('Bahan tidak ditemukan. Muat ulang Master Harga Bahan.',true);

    status('Memeriksa penggunaan bahan sebelum dihapus...');
    const [consumption,orders,snapshots]=await Promise.all([
      supabaseClient.from('hpp_size_consumption').select('consumption_id',{count:'exact',head:true}).eq('material_id',id),
      supabaseClient.from('orders').select('order_id',{count:'exact',head:true}).eq('material_id',id),
      supabaseClient.from('order_item_hpp_snapshots').select('snapshot_id',{count:'exact',head:true}).eq('material_id',id)
    ]);
    const checkError=consumption.error||orders.error||snapshots.error;
    if(checkError) throw checkError;

    const consumptionCount=Number(consumption.count||0);
    const orderCount=Number(orders.count||0);
    const snapshotCount=Number(snapshots.count||0);
    const confirmMessage=[
      'Hapus bahan "'+material.material_name+'"?',
      '',
      'Data yang terdampak:',
      '• Konsumsi kain per ukuran yang dihapus: '+consumptionCount,
      '• Order lama yang dilepas dari Master Bahan: '+orderCount,
      '• Snapshot HPP item yang dilepas dari Master Bahan: '+snapshotCount,
      '',
      'Nama bahan, harga/waste snapshot, dan nilai HPP historis order tetap dipertahankan. Data konsumsi ukuran khusus bahan ini akan dihapus.',
      '',
      'Penghapusan tidak dapat dibatalkan.'
    ].join('\\n');
    if(!confirm(confirmMessage)) {
      status('Penghapusan bahan dibatalkan.');
      return;
    }

    status('Menghapus bahan dari Master Harga Bahan...');
    const {data,error}=await supabaseClient.rpc('hpp_delete_material',{p_material_id:id});
    if(error) throw error;
    const result=Array.isArray(data)?data[0]:(data||{});
    await load();
    status('Bahan "'+(result.material_name||material.material_name)+'" berhasil dihapus. Konsumsi dihapus: '+Number(result.deleted_consumption_rows||0)+'. Order lama tetap tersimpan.');
  }

  async function deleteConsumption(id) {
    if(!ownerOnly() || !confirm('Hapus data konsumsi ukuran ini?')) return;
    const {error}=await supabaseClient.from('hpp_size_consumption').delete().eq('consumption_id',id);
    if(error) throw error; await load();
  }
  async function deleteRule(id) {
    if(!ownerOnly() || !confirm('Hapus aturan biaya ini?')) return;
    const {error}=await supabaseClient.from('hpp_cost_rules').delete().eq('cost_rule_id',id);
    if(error) throw error; await load();
  }
  function findRule(component, app, category, size, sleeve, materialGroup) {
    const matches=rules.filter(r=>r.active && r.cost_component===component &&
      (r.rate_basis||'per_piece')==='per_piece' &&
      (!r.application_type || r.application_type===app) &&
      (!r.material_group || r.material_group===materialGroup) &&
      (!r.category || r.category===category) && (!r.size || r.size===size) &&
      (!r.sleeve || r.sleeve===sleeve));
    matches.sort((a,b)=>{
      const score=r=>[r.application_type,r.material_group,r.category,r.size,r.sleeve].filter(Boolean).length;
      return score(b)-score(a);
    });
    return matches[0] || null;
  }
  function updateDtfMasterPreview() {
    const price=Number($('hpp-dtf-price')?.value||0), width=Number($('hpp-dtf-width')?.value||0), efficiency=Number($('hpp-dtf-efficiency')?.value||0);
    const cost=price/(width*100*(efficiency/100));
    if($('hpp-dtf-cost-preview')) $('hpp-dtf-cost-preview').textContent = Number.isFinite(cost)&&cost>0
      ? 'Biaya efektif: '+money(cost)+' / cm² (sebelum pembulatan dan penataan desain).'
      : 'Isi harga maklon, lebar roll dari vendor, dan efisiensi pemakaian untuk mengaktifkan HPP DTF.';
  }
  async function saveDtfMaster(e) {
    e.preventDefault(); if(!ownerOnly()) return;
    const data={price_per_meter:Number($('hpp-dtf-price').value),roll_width_cm:Number($('hpp-dtf-width').value),efficiency_percent:Number($('hpp-dtf-efficiency').value),active:true,updated_at:new Date().toISOString()};
    if(!Number.isFinite(data.price_per_meter)||data.price_per_meter<0) return status('Harga maklon DTF tidak valid.',true);
    if(!Number.isFinite(data.roll_width_cm)||data.roll_width_cm<=0) return status('Lebar roll DTF harus diisi sesuai ukuran vendor.',true);
    if(!Number.isFinite(data.efficiency_percent)||data.efficiency_percent<=0||data.efficiency_percent>100) return status('Efisiensi DTF harus di atas 0 dan maksimal 100%.',true);
    if(!dtfMaster?.tenant_id) throw new Error('Master DTF untuk tenant aktif belum tersedia. Muat ulang konfigurasi atau hubungi Owner.');
    const {error}=await supabaseClient.from('hpp_dtf_master').update(data).eq('tenant_id',dtfMaster.tenant_id);
    if(error) throw error;
    await load();
    status('Master DTF tersimpan. Perubahan hanya berlaku untuk perhitungan pesanan baru.');
  }
  function preview() {
    if(!$('hpp-preview-result')) return;
    const material=materials.find(m=>m.material_id===$('hpp-preview-material').value);
    const materialGroup=normalizeMaterialGroup(material?.material_group || material?.material_name);
    const category=$('hpp-preview-category').value, size=$('hpp-preview-size').value, sleeve=$('hpp-preview-sleeve').value, app=$('hpp-preview-app').value;
    const orderQty=Math.max(1,Math.floor(Number($('hpp-preview-qty')?.value||1)));
    const qtyInput=$('hpp-preview-qty');
    if(qtyInput && String(qtyInput.value)!==String(orderQty)) qtyInput.value=orderQty;
    const c=consumptions.find(x=>x.active && x.material_id===material?.material_id && x.category===category && x.size===size && x.sleeve===sleeve);
    if(!material || !c) {
      $('hpp-preview-result').innerHTML='<p class="text-amber-700">Data konsumsi kain untuk kombinasi bahan, kategori, ukuran, dan lengan ini belum diatur.</p>';
      return;
    }
    const fabric=Number(c.kg_per_piece)*Number(material.price_per_kg)*(1+Number(material.waste_percent||0)/100);
    const pieceParts=['jahit','aplikasi','overhead','finishing','aksesoris'].map(k=>({key:k,rule:findRule(k,app,category,size,sleeve,materialGroup)}));
    const pieceValues=pieceParts.map(x=>({
      label:x.key==='jahit'?'Potong + Jahit':x.key==='aplikasi'?'Sablon / Aplikasi':x.key==='aksesoris'?'Aksesori':x.key[0].toUpperCase()+x.key.slice(1),
      amount:Number(x.rule?.rate_amount||0)
    }));
    const extraMaterials=rules.filter(r=>r.active && r.cost_component==='bahan_tambahan' &&
      r.product_group==='Kaos' && String(r.cost_label||'').trim() &&
      !r.application_type && !r.material_group && !r.category && !r.size && !r.sleeve);
    const extraPieceValues=extraMaterials
      .filter(r=>(r.rate_basis||'per_piece')==='per_piece')
      .map(r=>({label:r.cost_label,amount:Number(r.rate_amount||0)}));
    const extraOrderValues=extraMaterials
      .filter(r=>r.rate_basis==='per_order')
      .map(r=>({label:r.cost_label,amount:Number(r.rate_amount||0)}));
    let dtfArea=0, dtfLength=0, dtfCost=0;
    if(app==='Sablon DTF') {
      const width=Number($('hpp-preview-dtf-width')?.value||0), height=Number($('hpp-preview-dtf-height')?.value||0);
      if(!dtfMaster || !Number(dtfMaster.roll_width_cm) || !Number(dtfMaster.efficiency_percent)) {
        $('hpp-preview-result').innerHTML='<p class="text-amber-700">Lengkapi lebar roll DTF dari vendor pada Master Maklon DTF terlebih dahulu.</p>'; return;
      }
      if(width<=0 || height<=0) {
        $('hpp-preview-result').innerHTML='<p class="text-amber-700">Masukkan lebar dan tinggi desain DTF untuk simulasi.</p>'; return;
      }
      dtfArea=width*height;
      dtfLength=dtfArea/(Number(dtfMaster.roll_width_cm)*100*(Number(dtfMaster.efficiency_percent)/100));
      dtfCost=dtfLength*Number(dtfMaster.price_per_meter);
    }
    const perPieceCosts=pieceValues.concat(extraPieceValues);
    if(dtfCost>0) perPieceCosts.push({label:'Maklon DTF berdasarkan luas desain',amount:dtfCost});
    const perPieceSubtotal=fabric+perPieceCosts.reduce((sum,x)=>sum+x.amount,0);
    const perOrderSubtotal=extraOrderValues.reduce((sum,x)=>sum+x.amount,0);
    const perPieceAllocation=perOrderSubtotal/orderQty;
    const totalPerPiece=perPieceSubtotal+perPieceAllocation;
    const totalOrder=perPieceSubtotal*orderQty+perOrderSubtotal;
    const rows=perPieceCosts.map(x=>'<div class="text-slate-500">'+esc(x.label)+'</div><b class="text-right">'+money(x.amount)+'</b>').join('');
    const orderRows=extraOrderValues.map(x=>'<div class="text-slate-500">'+esc(x.label)+' / order</div><b class="text-right">'+money(x.amount)+'</b>').join('');
    $('hpp-preview-result').innerHTML=`<div class="space-y-3 text-sm">
      <div class="flex justify-between"><span class="text-slate-500">Jumlah produk dalam order</span><b>${orderQty} pcs</b></div>
      <div class="grid grid-cols-2 gap-2">
        <div class="text-slate-500">Kebutuhan kain / pcs</div><b class="text-right">${Number(c.kg_per_piece).toFixed(5)} kg</b>
        <div class="text-slate-500">Biaya kain + waste / pcs</div><b class="text-right">${money(fabric)}</b>
        ${app==='Sablon DTF'?'<div class="text-slate-500">Luas desain DTF / pcs</div><b class="text-right">'+dtfArea.toFixed(2)+' cm²</b><div class="text-slate-500">Panjang film DTF / pcs</div><b class="text-right">'+dtfLength.toFixed(5)+' m</b>':''}
        ${rows}
        ${orderRows}
        ${perOrderSubtotal>0?'<div class="text-slate-500">Alokasi biaya per order / pcs</div><b class="text-right">'+money(perPieceAllocation)+'</b>':''}
      </div>
      <div class="border-t pt-3 space-y-1">
        <div class="flex justify-between font-black text-base"><span>HPP per pcs</span><span class="text-emerald-700">${money(totalPerPiece)}</span></div>
        <div class="flex justify-between"><span class="text-slate-500">Estimasi total untuk ukuran terpilih</span><b>${money(totalOrder)}</b></div>
      </div>
    </div>`;
  }
  window.hppEditMaterial=(...a)=>editMaterial(...a);
  window.hppMapMaterial=(...a)=>mapMaterial(...a).catch(e=>status(e.message,true));
  window.hppCancelMaterialEdit=cancelMaterialEdit;
  window.hppToggleMaterial=(...a)=>toggleMaterial(...a).catch(e=>status(e.message,true));
  window.hppDeleteMaterial=(...a)=>deleteMaterial(...a).catch(e=>status(e.message,true));
  window.hppDeleteConsumption=(...a)=>deleteConsumption(...a).catch(e=>status(e.message,true));
  window.hppDeleteRule=(...a)=>deleteRule(...a).catch(e=>status(e.message,true));
  window.loadHppSettings=()=>load().catch(e=>status(e.message,true));
  window.hppPreview=preview;
  document.addEventListener('DOMContentLoaded',()=>{
    $('hpp-material-form')?.addEventListener('submit',e=>addMaterial(e).catch(err=>status(err.message,true)));
    $('hpp-material-cancel')?.addEventListener('click',cancelMaterialEdit);
    $('hpp-consumption-form')?.addEventListener('submit',e=>addConsumption(e).catch(err=>status(err.message,true)));
    $('hpp-rule-form')?.addEventListener('submit',e=>addRule(e).catch(err=>status(err.message,true)));
    $('hpp-rule-component')?.addEventListener('change',refreshRuleForm);
    $('hpp-rule-extra-basis')?.addEventListener('change',refreshRuleForm);
    refreshRuleForm();
    ['hpp-preview-material','hpp-preview-category','hpp-preview-size','hpp-preview-sleeve','hpp-preview-app','hpp-preview-qty','hpp-preview-dtf-width','hpp-preview-dtf-height'].forEach(id=>$(id)?.addEventListener('input',preview));
    ['hpp-dtf-price','hpp-dtf-width','hpp-dtf-efficiency'].forEach(id=>$(id)?.addEventListener('input',updateDtfMasterPreview));
    $('hpp-dtf-master-form')?.addEventListener('submit',e=>saveDtfMaster(e).catch(err=>status(err.message,true)));
  });
})();