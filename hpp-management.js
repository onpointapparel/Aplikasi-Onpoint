/* ONPOINT HPP V1 — master data and size-based preview */
(() => {
  const $ = (id) => document.getElementById(id);
  const money = (n) => (typeof formatRp === 'function' ? formatRp(Number(n || 0)) : 'Rp ' + Number(n || 0).toLocaleString('id-ID'));
  const esc = (v) => String(v ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  let materials = [], consumptions = [], rules = [];
  const appTypes = ['Sablon DTF','Sablon Plastisol','Jersey','Bordir'];
  const sizes = ['XS','S','M','L','XL','XXL','3XL','4XL'];
  const components = [
    ['potong','Potong'],['jahit','Jahit'],['aplikasi','Sablon / Aplikasi'],
    ['packing','Packing'],['overhead','Overhead'],['finishing','Finishing'],['aksesoris','Aksesori']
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
    const [m,c,r] = await Promise.all([
      supabaseClient.from('hpp_material_rates').select('*').order('material_name'),
      supabaseClient.from('hpp_size_consumption').select('*, hpp_material_rates(material_name,price_per_kg,waste_percent)').order('category').order('size'),
      supabaseClient.from('hpp_cost_rules').select('*').order('cost_component').order('application_type')
    ]);
    const err = m.error || c.error || r.error;
    if(err) throw err;
    materials=m.data||[]; consumptions=c.data||[]; rules=r.data||[];
    render();
    status('Konfigurasi HPP berhasil dimuat.');
  }
  function render() {
    if(!$('hpp-material-rows')) return;
    $('hpp-material-rows').innerHTML = materials.map(m => `
      <tr class="border-t"><td class="p-2 font-semibold">${esc(m.material_name)}</td><td class="p-2">${esc(m.material_group)}</td><td class="p-2 text-right">${money(m.price_per_kg)}</td><td class="p-2 text-right">${Number(m.waste_percent||0)}%</td><td class="p-2">${m.active?'Aktif':'Nonaktif'}</td><td class="p-2 text-right"><button class="text-rose-600 font-bold" onclick="hppToggleMaterial('${m.material_id}',${!m.active})">${m.active?'Nonaktifkan':'Aktifkan'}</button></td></tr>`).join('') || '<tr><td colspan="6" class="p-3 text-center text-slate-400">Belum ada bahan. Tambahkan harga kain per kg.</td></tr>';
    const opts = materials.filter(m=>m.active).map(m=>`<option value="${m.material_id}">${esc(m.material_name)} — ${money(m.price_per_kg)}/kg</option>`).join('');
    ['hpp-cons-material','hpp-preview-material'].forEach(id=>{if($(id)) $(id).innerHTML=opts || '<option value="">Tambahkan bahan terlebih dahulu</option>';});
    $('hpp-consumption-rows').innerHTML = consumptions.map(c=>`
      <tr class="border-t"><td class="p-2">${esc(c.hpp_material_rates?.material_name || materials.find(m=>m.material_id===c.material_id)?.material_name || '-')}</td><td class="p-2">${esc(c.category)}</td><td class="p-2">${esc(c.size)}</td><td class="p-2">${esc(c.sleeve)}</td><td class="p-2 text-right">${Number(c.kg_per_piece).toFixed(5)} kg</td><td class="p-2 text-right"><button class="text-rose-600 font-bold" onclick="hppDeleteConsumption('${c.consumption_id}')">Hapus</button></td></tr>`).join('') || '<tr><td colspan="6" class="p-3 text-center text-slate-400">Belum ada data konsumsi ukuran.</td></tr>';
    $('hpp-rule-rows').innerHTML = rules.map(r=>{
      const scope = [
        r.material_group ? 'Bahan: '+materialLabel(r.material_group) : '',
        r.category,r.size,r.sleeve
      ].filter(Boolean).join(' / ') || 'Semua ukuran';
      return `<tr class="border-t"><td class="p-2">${esc(r.application_type || 'Semua')}</td><td class="p-2">${esc(r.cost_component)}</td><td class="p-2">${esc(scope)}</td><td class="p-2 text-right">${money(r.rate_amount)} / ${r.rate_basis==='per_kg'?'kg':'pcs'}</td><td class="p-2 text-right"><button class="text-rose-600 font-bold" onclick="hppDeleteRule('${r.cost_rule_id}')">Hapus</button></td></tr>`;
    }).join('') || '<tr><td colspan="5" class="p-3 text-center text-slate-400">Belum ada tarif biaya produksi.</td></tr>';
    $('hpp-cons-material').value=materials.find(m=>m.active)?.material_id || '';
    $('hpp-preview-material').value=materials.find(m=>m.active)?.material_id || '';
    preview();
  }
  async function addMaterial(e) {
    e.preventDefault(); if(!ownerOnly()) return;
    const data={material_name:$('hpp-material-name').value.trim(),material_group:$('hpp-material-group').value,price_per_kg:Number($('hpp-material-price').value||0),waste_percent:Number($('hpp-material-waste').value||0),updated_at:new Date().toISOString()};
    if(!data.material_name) return status('Nama bahan wajib diisi.',true);
    const {error}=await supabaseClient.from('hpp_material_rates').insert(data);
    if(error) throw error;
    $('hpp-material-form').reset(); await load();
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
    const materialGroup=component==='jahit' ? $('hpp-rule-material').value : null;
    const data={product_group:'Kaos',application_type:component==='aplikasi' && $('hpp-rule-app').value!=='*' ? $('hpp-rule-app').value : null,cost_component:component,material_group:materialGroup,category:component==='jahit'?null:($('hpp-rule-category').value||null),size:component==='jahit'?null:($('hpp-rule-size').value||null),sleeve:component==='jahit'?null:($('hpp-rule-sleeve').value||null),rate_basis:'per_piece',rate_amount:Number($('hpp-rule-amount').value||0),notes:$('hpp-rule-notes').value.trim(),updated_at:new Date().toISOString()};
    if(data.rate_amount<0) return status('Tarif tidak boleh negatif.',true);
    if(component==='jahit' && !materialGroup) return status('Pilih bahan untuk menetapkan tarif jahit.',true);
    const existing=rules.find(r=>r.active && r.product_group===data.product_group && r.cost_component===data.cost_component && (r.application_type||null)===data.application_type && (r.material_group||null)===data.material_group && (r.category||null)===data.category && (r.size||null)===data.size && (r.sleeve||null)===data.sleeve);
    const query=existing
      ?supabaseClient.from('hpp_cost_rules').update({...data,updated_at:new Date().toISOString()}).eq('cost_rule_id',existing.cost_rule_id)
      :supabaseClient.from('hpp_cost_rules').insert(data);
    const {error}=await query;
    if(error) throw error;
    $('hpp-rule-amount').value=''; $('hpp-rule-notes').value=''; await load();
  }
  async function toggleMaterial(id,active) {
    if(!ownerOnly()) return;
    const {error}=await supabaseClient.from('hpp_material_rates').update({active,updated_at:new Date().toISOString()}).eq('material_id',id);
    if(error) throw error; await load();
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
  function preview() {
    if(!$('hpp-preview-result')) return;
    const material=materials.find(m=>m.material_id===$('hpp-preview-material').value);
    const materialGroup=normalizeMaterialGroup(material?.material_group || material?.material_name);
    const category=$('hpp-preview-category').value, size=$('hpp-preview-size').value, sleeve=$('hpp-preview-sleeve').value, app=$('hpp-preview-app').value;
    const c=consumptions.find(x=>x.active && x.material_id===material?.material_id && x.category===category && x.size===size && x.sleeve===sleeve);
    if(!material || !c) {
      $('hpp-preview-result').innerHTML='<p class="text-amber-700">Data konsumsi kain untuk kombinasi bahan, kategori, ukuran, dan lengan ini belum diatur.</p>'; return;
    }
    const fabric=Number(c.kg_per_piece)*Number(material.price_per_kg)*(1+Number(material.waste_percent||0)/100);
    const parts=['potong','jahit','aplikasi','packing','overhead','finishing','aksesoris'].map(k=>({key:k,rule:findRule(k,app,category,size,sleeve,materialGroup)}));
    const values=parts.map(x=>({label:x.key,amount:Number(x.rule?.rate_amount||0)}));
    const total=fabric+values.reduce((s,x)=>s+x.amount,0);
    $('hpp-preview-result').innerHTML=`<div class="grid grid-cols-2 gap-2 text-sm"><div class="text-slate-500">Kebutuhan kain</div><b class="text-right">${Number(c.kg_per_piece).toFixed(5)} kg</b><div class="text-slate-500">Biaya kain + waste</div><b class="text-right">${money(fabric)}</b>${values.map(x=>`<div class="text-slate-500 capitalize">${esc(x.label)}</div><b class="text-right">${money(x.amount)}</b>`).join('')}<div class="col-span-2 border-t pt-2 flex justify-between font-black text-base"><span>HPP per pcs</span><span class="text-emerald-700">${money(total)}</span></div></div>`;
  }
  window.hppToggleMaterial=(...a)=>toggleMaterial(...a).catch(e=>status(e.message,true));
  window.hppDeleteConsumption=(...a)=>deleteConsumption(...a).catch(e=>status(e.message,true));
  window.hppDeleteRule=(...a)=>deleteRule(...a).catch(e=>status(e.message,true));
  window.loadHppSettings=()=>load().catch(e=>status(e.message,true));
  window.hppPreview=preview;
  document.addEventListener('DOMContentLoaded',()=>{
    $('hpp-material-form')?.addEventListener('submit',e=>addMaterial(e).catch(err=>status(err.message,true)));
    $('hpp-consumption-form')?.addEventListener('submit',e=>addConsumption(e).catch(err=>status(err.message,true)));
    $('hpp-rule-form')?.addEventListener('submit',e=>addRule(e).catch(err=>status(err.message,true)));
    ['hpp-preview-material','hpp-preview-category','hpp-preview-size','hpp-preview-sleeve','hpp-preview-app'].forEach(id=>$(id)?.addEventListener('change',preview));
  });
})();