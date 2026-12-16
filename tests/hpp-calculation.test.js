const test = require('node:test');
const assert = require('node:assert/strict');
const HPP = require('../hpp-calculation.js');

const order = {
  id: 'ORD-TEST',
  sablon: 'Sablon Plastisol',
  kain: 'Cotton Combed 24S',
  materialId: 'MAT-COTTON',
  materialGroupSnapshot: 'cotton',
  fabricPricePerKgSnapshot: 138000,
  fabricWastePercentSnapshot: 10
};
const materials = [
  { material_id: 'MAT-COTTON', material_name: 'Cotton Combed 24S', material_group: 'cotton', price_per_kg: 138000, waste_percent: 10 }
];
const consumptions = [
  { product_group: 'Kaos', material_id: 'MAT-COTTON', category: 'Dewasa', size: 'L', sleeve: 'Pendek', kg_per_piece: 0.25, active: true }
];
const rules = [
  { cost_component: 'jahit', material_group: 'cotton', rate_basis: 'per_piece', rate_amount: 4000, active: true },
  { cost_component: 'aplikasi', application_type: 'Sablon Plastisol', rate_basis: 'per_piece', rate_amount: 4000, active: true },
  { cost_component: 'bahan_tambahan', cost_label: 'Plastik Packing', rate_basis: 'per_piece', rate_amount: 220, active: true },
  { cost_component: 'bahan_tambahan', cost_label: 'Plastik Kresek', rate_basis: 'per_order', rate_amount: 400, active: true }
];

test('calculates fabric with waste, sewing, plastisol, and allocated packaging', () => {
  const result = HPP.calculateOrder({
    order, materials, consumptions, rules,
    items: [{ item_id: 'ITEM-1', category: 'Dewasa', size: 'L', sleeve: 'Pendek', qty: 2, price: 80000 }]
  });
  assert.equal(result.complete, true);
  assert.equal(result.snapshots.length, 1);
  assert.equal(result.snapshots[0].fabric_cost_per_piece, 37950);
  assert.equal(result.snapshots[0].cut_cost_per_piece, 0);
  assert.equal(result.snapshots[0].sew_cost_per_piece, 4000);
  assert.equal(result.snapshots[0].application_cost_per_piece, 4000);
  assert.equal(result.snapshots[0].packing_cost_per_piece, 420);
  assert.equal(result.snapshots[0].per_order_cost_total, 400);
  assert.equal(result.snapshots[0].per_order_allocation_per_piece, 200);
  assert.equal(result.snapshots[0].packing_cost_before_per_order_per_piece, 220);
  assert.equal(result.snapshots[0].unit_hpp_before_per_order, 46170);
  assert.equal(result.snapshots[0].total_unit_hpp, 46370);
  assert.equal(result.totals.total, 92740);
  assert.equal(result.totals.fabric, 75900);
  assert.equal(result.totals.print, 8000);
  assert.equal(result.totals.sew, 8000);
  assert.equal(result.totals.pack, 840);
});

test('uses polyester alias and calculates DTF maklon from design area without DTF labor', () => {
  const result = HPP.calculateOrder({
    order: { ...order, sablon: 'Sablon DTF', materialGroupSnapshot: 'polyester', fabricPricePerKgSnapshot: 70000, fabricWastePercentSnapshot: 8 },
    materials: [{ ...materials[0], material_group: 'polyester', price_per_kg: 70000, waste_percent: 8 }],
    consumptions: [{ ...consumptions[0], kg_per_piece: 0.2 }],
    rules: [
      { cost_component: 'jahit', material_group: 'poliester', rate_basis: 'per_piece', rate_amount: 4000, active: true },
      { cost_component: 'bahan_tambahan', rate_basis: 'per_piece', rate_amount: 220, active: true }
    ],
    dtfMaster: { price_per_meter: 28000, roll_width_cm: 58, efficiency_percent: 90, active: true },
    items: [{ item_id: 'ITEM-2', category: 'Dewasa', size: 'L', sleeve: 'Pendek', qty: 1,
      dtfDesigns: [{ position: 'Dada', width_cm: 10, height_cm: 10 }] }]
  });
  assert.equal(result.complete, true);
  assert.ok(Math.abs(result.snapshots[0].fabric_cost_per_piece - 15120) < 0.001);
  assert.equal(result.snapshots[0].application_cost_per_piece, 0);
  assert.equal(result.snapshots[0].sew_cost_per_piece, 4000);
  assert.equal(result.snapshots[0].dtf_total_area_cm2, 100);
  assert.equal(result.snapshots[0].dtf_roll_width_cm, 58);
  assert.equal(result.snapshots[0].dtf_efficiency_percent, 90);
  assert.ok(Math.abs(result.snapshots[0].dtf_cost_per_piece - 536.39846743295) < 0.001);
  assert.ok(Math.abs(result.totals.total - 19876.39846743295) < 0.001);
});

test('adds multiple DTF positions and multiplies all pieces including bonus quantity', () => {
  const result = HPP.calculateOrder({
    order: { ...order, sablon: 'Sablon DTF' },
    materials, consumptions,
    rules: [{ cost_component:'jahit', material_group:'cotton', rate_basis:'per_piece', rate_amount:4000, active:true }],
    dtfMaster: { price_per_meter:28000, roll_width_cm:58, efficiency_percent:90, active:true },
    items: [{ item_id:'DTF-MULTI', category:'Dewasa', size:'L', sleeve:'Pendek', qty:3, bonus:true,
      dtfDesigns:[
        {position:'Dada',width_cm:10,height_cm:10},
        {position:'Punggung',width_cm:30,height_cm:35}
      ] }]
  });
  assert.equal(result.complete,true);
  assert.equal(result.totalQty,3);
  assert.equal(result.snapshots[0].dtf_total_area_cm2,1150);
  assert.ok(Math.abs(result.snapshots[0].dtf_cost_per_piece - 6168.582375478927) < 0.001);
  assert.ok(Math.abs(result.totals.print - 18505.74712643678) < 0.001);
});

test('keeps DTF HPP incomplete until vendor roll width and efficiency are confirmed', () => {
  const result = HPP.calculateOrder({
    order: { ...order, sablon:'Sablon DTF' }, materials, consumptions, rules,
    dtfMaster: { price_per_meter:28000, roll_width_cm:null, efficiency_percent:null, active:false },
    items: [{item_id:'DTF-UNCONFIGURED',category:'Dewasa',size:'L',sleeve:'Pendek',qty:1,
      dtfDesigns:[{position:'Dada',width_cm:10,height_cm:10}]}]
  });
  assert.equal(result.complete,false);
  assert.deepEqual(result.snapshots,[]);
  assert.match(result.missingInputs.join(' '),/Master DTF maklon belum tersedia/);
});

test('rejects DTF order when design dimensions are missing', () => {
  const result = HPP.calculateOrder({
    order: { ...order, sablon:'Sablon DTF' }, materials, consumptions, rules,
    dtfMaster: { price_per_meter:28000, roll_width_cm:58, efficiency_percent:90, active:true },
    items: [{item_id:'DTF-MISSING',category:'Dewasa',size:'L',sleeve:'Pendek',qty:1}]
  });
  assert.equal(result.complete,false);
  assert.deepEqual(result.snapshots,[]);
  assert.match(result.missingInputs.join(' '),/ukuran desain DTF/);
});

test('includes bonus pieces in production HPP', () => {
  const result = HPP.calculateOrder({
    order, materials, consumptions, rules,
    items: [
      { item_id: 'ITEM-3', category: 'Dewasa', size: 'L', sleeve: 'Pendek', qty: 2, price: 80000, bonus: false },
      { item_id: 'ITEM-4', category: 'Dewasa', size: 'L', sleeve: 'Pendek', qty: 1, price: 0, bonus: true }
    ]
  });
  assert.equal(result.complete, true);
  assert.equal(result.totalQty, 3);
  assert.equal(result.snapshots.length, 2);
  assert.equal(result.totals.total, 3 * 37950 + 3 * 4000 + 3 * 4000 + 3 * 220 + 400);
});

test('does not create partial snapshots when a size consumption is missing', () => {
  const result = HPP.calculateOrder({
    order, materials, consumptions, rules,
    items: [{ item_id: 'ITEM-5', category: 'Dewasa', size: 'XL', sleeve: 'Pendek', qty: 1 }]
  });
  assert.equal(result.complete, false);
  assert.deepEqual(result.snapshots, []);
  assert.equal(result.totals.total, 0);
  assert.match(result.missingInputs.join(' '), /konsumsi kain per ukuran belum diatur/);
});

test('does not add a separate cutting fee on top of the sewing rate', () => {
  const result = HPP.calculateOrder({
    order, materials, consumptions, rules,
    items: [{ item_id: 'ITEM-6', category: 'Dewasa', size: 'L', sleeve: 'Pendek', qty: 1 }]
  });
  assert.equal(result.snapshots[0].cut_cost_per_piece, 0);
  assert.equal(result.snapshots[0].sew_cost_per_piece, 4000);
});


test('includes per-kilogram additional materials in each item HPP', () => {
  const result = HPP.calculateOrder({
    order, materials, consumptions,
    rules: [
      ...rules,
      { cost_component:'bahan_tambahan', cost_label:'Bahan per kg', rate_basis:'per_kg', rate_amount:10000, active:true }
    ],
    items: [{ item_id:'ITEM-PER-KG',category:'Dewasa',size:'L',sleeve:'Pendek',qty:1 }]
  });
  assert.equal(result.complete,true);
  assert.ok(Math.abs(result.snapshots[0].packing_cost_per_piece - 3120) < 0.001);
  assert.ok(Math.abs(result.snapshots[0].total_unit_hpp - 49070) < 0.001);
});
