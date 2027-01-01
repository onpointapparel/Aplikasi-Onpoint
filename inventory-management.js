/* ONPOINT inventory management — staging feature */
(() => {
  const $ = id => document.getElementById(id);
  const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const rp = n => typeof formatRp === 'function' ? formatRp(Number(n || 0)) : 'Rp ' + Number(n || 0).toLocaleString('id-ID');
  let stocks = [];
  let purchaseRowSeq = 0;

  function ownerOnly() {
    if (String(typeof appData !== 'undefined' ? appData.role : '').toLowerCase() !== 'owner') {
      if (typeof showToast === 'function') showToast('Fitur persediaan dan pembelian hanya dapat dikelola Owner.', 'error');
      return false;
    }
    return true;
  }
  function toast(msg, type='success') {
    if (typeof showToast === 'function') showToast(msg, type);
    else alert(msg);
  }
  async function loadStocks() {
    const {data,error}=await supabaseClient.from('stock')
      .select('stock_id,type,name,qty,unit,min_qty,supplier,note,average_unit_cost')
      .order('type').order('name');
    if(error) throw error;
    stocks=data||[];
    if(typeof appData !== 'undefined') appData.stock=stocks.map(x=>({
      id:x.stock_id,type:x.type,name:x.name,qty:Number(x.qty||0),unit:x.unit,
      minQty:Number(x.min_qty||0),supplier:x.supplier||'',note:x.note||'',
      averageUnitCost:Number(x.average_unit_cost||0)
    }));
    renderInventory();
    return stocks;
  }
  function stockCard(s) {
    const low=Number(s.qty||0)<=Number(s.min_qty||0);
    return '<div class="flex justify-between items-center gap-2 p-3 bg-slate-50 rounded-xl border border-slate-200">'+
      '<div class="min-w-0"><span class="font-bold text-xs text-slate-800 block">'+esc(s.name)+'</span>'+
      '<span class="text-[10px] text-slate-400">ID: '+esc(s.stock_id)+' · '+esc(s.unit)+'</span>'+
      '<span class="text-[10px] text-slate-500 block">Rata-rata: '+rp(s.average_unit_cost)+'</span></div>'+
      '<div class="text-right shrink-0"><span class="font-extrabold text-sm '+(low?'text-rose-600':'text-slate-800')+'">'+Number(s.qty||0).toLocaleString('id-ID')+' <span class="text-[10px] font-normal">'+esc(s.unit)+'</span></span>'+
      (low?'<span class="text-[9px] text-rose-500 block font-bold">Stok minimum / menipis</span>':'')+'</div></div>';
  }
  function renderInventory() {
    const groups=[
      ['fabric-stock-list',['Kain']],
      ['ink-stock-list',['Cat']],
      ['accessory-stock-list',['Aksesoris','Packaging']]
    ];
    groups.forEach(([id,types])=>{
      const el=$(id); if(!el)return;
      const rows=stocks.filter(s=>types.includes(s.type));
      el.innerHTML=rows.length?rows.map(stockCard).join(''):'<p class="text-xs text-slate-400 text-center py-3">Belum ada item stok pada kategori ini.</p>';
    });
  }
  const legacyRender=window.renderStock;
  window.renderStock=function(){ if(typeof legacyRender==='function')legacyRender(); loadStocks().catch(e=>toast('Gagal memuat persediaan: '+e.message,'error')); };

  window.openAddStockModal=function(type) {
    if(!ownerOnly())return;
    const t=['Kain','Cat','Aksesoris','Packaging'].includes(type)?type:'Aksesoris';
    $('stk-type').value=t;
    $('modal-stock-title').textContent=t==='Kain'?'Input Stok Kain':t==='Cat'?'Input Stok Tinta / Cat':t==='Aksesoris'?'Input Aksesoris Produksi':'Input Plastik Packaging';
    $('modal-stock-header').className='bg-slate-900 text-white p-4 flex justify-between items-center';
    $('stk-label-name').textContent=t==='Kain'?'Jenis Kain / Warna':t==='Cat'?'Nama Tinta / Warna':t==='Aksesoris'?'Nama Aksesoris':'Nama Packaging';
    $('stk-name').placeholder=t==='Kain'?'Contoh: Cotton Combed 24S Hitam':t==='Cat'?'Contoh: Plastisol Super White':t==='Aksesoris'?'Contoh: Label woven, benang, kancing':'Contoh: Plastik packing 30x40';
    $('stk-unit').value=(t==='Kain'||t==='Cat')?'Kg':'Pcs';
    $('stk-qty').value='0';
    $('stk-submit-btn').textContent='Simpan Master Barang';
    openModal('modalStock');
  };
  window.handleSaveStock=async function(e) {
    e.preventDefault(); if(!ownerOnly())return;
    const type=$('stk-type').value, name=$('stk-name').value.trim(), unit=$('stk-unit').value.trim();
    const minQty=Number($('stk-qty').value||0), note='';
    if(!name||!unit||minQty<0){toast('Nama, satuan, dan batas minimum harus valid.','error');return;}
    const id='STK-'+Date.now().toString(36).toUpperCase();
    const btn=$('stk-submit-btn');btn.disabled=true;btn.textContent='Menyimpan...';
    try{
      const {data,error}=await supabaseClient.rpc('inventory_create_stock_item_atomic',{
        p_stock_id:id,p_type:type,p_name:name,p_unit:unit,p_min_qty:minQty,p_note:note
      });
      if(error)throw error;
      closeModal('modalStock');$('stk-name').value='';$('stk-qty').value='0';
      await loadStocks();
      toast('Master '+type+' berhasil ditambahkan. Saldo awal 0; catat pembelian untuk menambah stok.');
    }catch(err){toast('Master stok gagal disimpan: '+err.message,'error');}
    finally{btn.disabled=false;btn.textContent='Simpan Master Barang';}
  };

  function ensurePurchaseModal(){
    if($('inventory-purchase-modal'))return;
    const modal=document.createElement('div');
    modal.id='inventory-purchase-modal';
    modal.className='hidden fixed inset-0 z-[10010] bg-slate-950/60 p-3 sm:p-6 overflow-y-auto';
    modal.innerHTML='<div class="max-w-3xl mx-auto my-5 bg-white rounded-2xl shadow-2xl overflow-hidden">'+
      '<div class="bg-slate-900 text-white p-4 flex justify-between items-center"><div><h3 class="font-extrabold">Pembelian Bahan Baku & Persediaan</h3><p class="text-[11px] text-slate-300">Satu nota dapat berisi beberapa jenis barang.</p></div><button type="button" id="inventory-purchase-close" class="text-white text-xl">×</button></div>'+
      '<form id="inventory-purchase-form" class="p-4 sm:p-5 space-y-4 text-xs">'+
      '<div class="grid grid-cols-1 sm:grid-cols-2 gap-3"><label class="font-bold">Tanggal Pembelian<input id="inv-purchase-date" type="date" required class="mt-1 w-full border rounded-lg p-2.5"></label>'+
      '<label class="font-bold">Supplier<input id="inv-purchase-supplier" maxlength="160" placeholder="Nama supplier / toko" class="mt-1 w-full border rounded-lg p-2.5"></label>'+
      '<label class="font-bold">Dibayar Melalui<select id="inv-purchase-method" required class="mt-1 w-full border rounded-lg p-2.5"><option value="Tunai">Kas / Tunai</option><option value="BCA">Bank BCA</option><option value="Mandiri">Bank Mandiri</option><option value="BRI">Bank BRI</option><option value="QRIS">QRIS</option></select></label>'+
      '<label class="font-bold">Catatan<input id="inv-purchase-note" maxlength="250" placeholder="Nomor nota / keterangan" class="mt-1 w-full border rounded-lg p-2.5"></label></div>'+
      '<div class="flex items-center justify-between gap-2"><h4 class="font-extrabold text-slate-800">Daftar Barang Dibeli</h4><button type="button" id="inv-add-line" class="bg-indigo-50 text-indigo-700 rounded-lg px-3 py-2 font-bold">+ Tambah Barang</button></div>'+
      '<div class="overflow-x-auto"><table class="w-full text-left min-w-[620px]"><thead class="bg-slate-50 text-slate-500"><tr><th class="p-2">Item stok</th><th class="p-2">Jumlah</th><th class="p-2">Harga / unit</th><th class="p-2">Subtotal</th><th></th></tr></thead><tbody id="inv-purchase-lines"></tbody></table></div>'+
      '<div class="flex justify-end"><div class="text-right"><span class="text-slate-500">Total pembelian</span><div id="inv-purchase-total" class="text-xl font-extrabold text-slate-900">Rp 0</div></div></div>'+
      '<div class="rounded-lg bg-amber-50 border border-amber-200 p-3 text-[11px] text-amber-900">Pembelian menambah persediaan dan mencatat jurnal debit Persediaan (1310), kredit Kas/Bank. Pembelian tidak langsung dibebankan sebagai biaya operasional.</div>'+
      '<div class="flex justify-end gap-2 border-t pt-3"><button type="button" id="inv-purchase-cancel" class="border rounded-lg px-4 py-2 font-bold">Batal</button><button id="inv-purchase-submit" type="submit" class="bg-indigo-600 hover:bg-indigo-700 text-white rounded-lg px-4 py-2 font-bold">Simpan Pembelian</button></div></form></div>';
    document.body.appendChild(modal);
    $('inventory-purchase-close').onclick=closePurchaseModal;
    $('inv-purchase-cancel').onclick=closePurchaseModal;
    $('inv-add-line').onclick=()=>addPurchaseLine();
    $('inventory-purchase-form').onsubmit=savePurchase;
  }
  function closePurchaseModal(){const el=$('inventory-purchase-modal');if(el)el.classList.add('hidden');}
  function addPurchaseLine(){
    const body=$('inv-purchase-lines');if(!body)return;
    const id=++purchaseRowSeq;
    const options='<option value="">Pilih item stok</option>'+stocks.map(s=>'<option value="'+esc(s.stock_id)+'">'+esc(s.name)+' · '+esc(s.stock_id)+' · '+esc(s.unit)+'</option>').join('');
    const tr=document.createElement('tr');tr.className='border-t';tr.dataset.row=String(id);
    tr.innerHTML='<td class="p-2"><select class="inv-stock w-full min-w-48 border rounded p-2" required>'+options+'</select><div class="inv-unit text-[10px] text-slate-400 mt-1">Pilih item untuk melihat satuan</div></td>'+
      '<td class="p-2"><input class="inv-qty w-24 border rounded p-2" type="number" min="0.001" step="0.001" required placeholder="0"></td>'+
      '<td class="p-2"><input class="inv-cost w-32 border rounded p-2" type="number" min="1" step="0.01" required placeholder="Rp"></td>'+
      '<td class="p-2 inv-subtotal font-bold">Rp 0</td><td class="p-2"><button type="button" class="inv-remove text-rose-600 font-bold">Hapus</button></td>';
    body.appendChild(tr);
    const update=()=>{const q=Number(tr.querySelector('.inv-qty').value||0),c=Number(tr.querySelector('.inv-cost').value||0);tr.querySelector('.inv-subtotal').textContent=rp(q*c);updatePurchaseTotal();};
    tr.querySelector('.inv-stock').onchange=e=>{const st=stocks.find(x=>x.stock_id===e.target.value);tr.querySelector('.inv-unit').textContent=st?'Satuan: '+st.unit+' · Saldo: '+st.qty+' '+st.unit:'Pilih item untuk melihat satuan';};
    tr.querySelector('.inv-qty').oninput=update;tr.querySelector('.inv-cost').oninput=update;
    tr.querySelector('.inv-remove').onclick=()=>{tr.remove();updatePurchaseTotal();};
    updatePurchaseTotal();
  }
  function updatePurchaseTotal(){
    const total=[...$('inv-purchase-lines').querySelectorAll('tr')].reduce((a,tr)=>a+Number(tr.querySelector('.inv-qty').value||0)*Number(tr.querySelector('.inv-cost').value||0),0);
    $('inv-purchase-total').textContent=rp(total);
  }
  window.openInventoryPurchaseModal=async function(){
    if(!ownerOnly())return;
    ensurePurchaseModal();
    try{await loadStocks();}catch(e){toast('Gagal memuat item stok: '+e.message,'error');return;}
    $('inv-purchase-date').value=new Date().toISOString().slice(0,10);
    $('inv-purchase-supplier').value='';$('inv-purchase-note').value='';
    $('inv-purchase-lines').innerHTML='';purchaseRowSeq=0;addPurchaseLine();
    $('inventory-purchase-modal').classList.remove('hidden');
  };
  async function savePurchase(e){
    e.preventDefault();if(!ownerOnly())return;
    const lines=[...$('inv-purchase-lines').querySelectorAll('tr')].map(tr=>{
      const stockId=tr.querySelector('.inv-stock').value;
      const stock=stocks.find(s=>s.stock_id===stockId);
      return {stock_id:stockId,quantity:Number(tr.querySelector('.inv-qty').value),unit_cost:Number(tr.querySelector('.inv-cost').value),unit:stock?.unit||''};
    });
    if(!lines.length||lines.some(x=>!x.stock_id||x.quantity<=0||x.unit_cost<=0)){toast('Lengkapi item, jumlah, dan harga satuan setiap baris.','error');return;}
    const btn=$('inv-purchase-submit');btn.disabled=true;btn.textContent='Menyimpan...';
    try{
      const date=$('inv-purchase-date').value;
      const id='BUY-'+date.replaceAll('-','')+'-'+Math.random().toString(36).slice(2,8).toUpperCase();
      const {data,error}=await supabaseClient.rpc('inventory_save_purchase_atomic',{
        p_purchase_id:id,p_purchase_date:date,p_supplier:$('inv-purchase-supplier').value.trim(),
        p_payment_method:$('inv-purchase-method').value,p_note:$('inv-purchase-note').value.trim(),
        p_items:lines
      });
      if(error)throw error;
      closePurchaseModal();await loadStocks();
      toast('Pembelian tersimpan. Total '+rp(data?.total_amount||0)+'. Stok dan jurnal Persediaan sudah diperbarui.');
    }catch(err){toast('Pembelian gagal disimpan: '+err.message,'error');}
    finally{btn.disabled=false;btn.textContent='Simpan Pembelian';}
  }
  window.openFabricOpeningModal=function(){
    if(!ownerOnly())return;
    const items=[
      {stock_id:'FAB-COTTON-COMBED-24S',name:'Catton Combed 24S',quantity:2,unit:'kg',unit_cost:138000},
      {stock_id:'FAB-EMBOS',name:'Embos',quantity:0,unit:'kg',unit_cost:70000},
      {stock_id:'FAB-MILANO',name:'Milano',quantity:0,unit:'kg',unit_cost:60000},
      {stock_id:'FAB-POLYESTER-PE',name:'Poliester PE',quantity:5,unit:'kg',unit_cost:70000}
    ];
    const total=items.reduce((sum,x)=>sum+x.quantity*x.unit_cost,0);
    let modal=$('inventory-fabric-opening-modal');
    if(!modal){
      modal=document.createElement('div');modal.id='inventory-fabric-opening-modal';
      modal.className='hidden fixed inset-0 z-[10020] bg-slate-950/60 p-3 sm:p-6 overflow-y-auto';
      modal.innerHTML='<div class="max-w-xl mx-auto my-10 bg-white rounded-2xl shadow-2xl overflow-hidden">'+
        '<div class="bg-slate-900 text-white p-4"><h3 class="font-extrabold">Konfirmasi Saldo Awal Kain</h3><p class="text-xs text-slate-300 mt-1">Periksa data fisik sebelum dicatat ke buku stok.</p></div>'+
        '<div class="p-4 space-y-3 text-xs"><div id="inv-fabric-opening-rows" class="space-y-2"></div>'+
        '<div class="border-t pt-3 flex justify-between font-extrabold text-sm"><span>Total nilai saldo awal</span><span id="inv-fabric-opening-total"></span></div>'+
        '<p class="rounded-lg bg-amber-50 border border-amber-200 p-3 text-[11px] text-amber-900">Tindakan ini membuat master stok kain, mencatat mutasi OPENING untuk bahan yang memiliki saldo, dan menghubungkan ke Master HPP. Tidak membuat jurnal pembelian atau mengurangi kas/bank.</p>'+
        '<div class="flex justify-end gap-2 pt-2"><button type="button" id="inv-fabric-opening-cancel" class="border rounded-lg px-4 py-2 font-bold">Batal</button><button type="button" id="inv-fabric-opening-submit" class="bg-indigo-600 text-white rounded-lg px-4 py-2 font-bold">Konfirmasi & Catat Saldo Awal</button></div></div></div>';
      document.body.appendChild(modal);
      $('inv-fabric-opening-cancel').onclick=()=>modal.classList.add('hidden');
      $('inv-fabric-opening-submit').onclick=async()=>{
        if(!ownerOnly())return;
        const btn=$('inv-fabric-opening-submit');btn.disabled=true;btn.textContent='Mencatat...';
        try{
          const {data,error}=await supabaseClient.rpc('inventory_set_fabric_opening_balances',{p_items:items});
          if(error)throw error;
          modal.classList.add('hidden');await loadStocks();
          toast('Saldo awal kain berhasil dicatat. Nilai persediaan '+rp(data?.opening_value||0)+'.');
        }catch(err){toast('Saldo awal kain gagal dicatat: '+err.message,'error');}
        finally{btn.disabled=false;btn.textContent='Konfirmasi & Catat Saldo Awal';}
      };
    }
    $('inv-fabric-opening-rows').innerHTML=items.map(x=>'<div class="flex justify-between gap-3 border rounded-lg p-3"><div><b>'+esc(x.name)+'</b><div class="text-slate-500">'+x.quantity+' kg × '+rp(x.unit_cost)+'/kg</div></div><b>'+rp(x.quantity*x.unit_cost)+'</b></div>').join('');
    $('inv-fabric-opening-total').textContent=rp(total);
    modal.classList.remove('hidden');
  };
  document.addEventListener('DOMContentLoaded',()=>{ensurePurchaseModal();});
})();
