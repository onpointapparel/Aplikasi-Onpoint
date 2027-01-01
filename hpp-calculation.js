/* ONPOINT HPP calculation engine.
 * Pure calculation only: no database writes and no mutation of historical data.
 */
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.ONPOINT_HPP = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  const VERSION = 'hpp-v6-customer-supplied-material-no-sewing';
  const num = value => Number.isFinite(Number(value)) ? Number(value) : 0;
  const norm = value => String(value == null ? '' : value).trim().toLowerCase();

  function normalizeMaterialGroup(value) {
    const v = norm(value);
    if (/polyester|poliester|(^|[^a-z])pe([^a-z]|$)/.test(v)) return 'poliester';
    if (/jersey|dry\\s*-?\\s*fit|drifit|embos|milano/.test(v)) return 'jersey';
    if (/cotton|katun|combed|carded/.test(v)) return 'cotton';
    return '';
  }

  function normalizeApplication(value) {
    const v = norm(value);
    if (v.includes('plastisol')) return 'Sablon Plastisol';
    if (v.includes('dtf')) return 'Sablon DTF';
    if (v.includes('jersey')) return 'Jersey';
    if (v.includes('bordir')) return 'Bordir';
    return String(value || '').trim();
  }

  function matchesRule(rule, component, app, category, size, sleeve, materialGroup) {
    if (rule.active === false || rule.cost_component !== component) return false;
    if (rule.product_group && rule.product_group !== 'Kaos') return false;
    if (!['per_piece', null, undefined, ''].includes(rule.rate_basis || 'per_piece')) return false;
    if (rule.application_type && rule.application_type !== app) return false;
    if (rule.material_group && normalizeMaterialGroup(rule.material_group) !== materialGroup) return false;
    if (rule.category && rule.category !== category) return false;
    if (rule.size && rule.size !== size) return false;
    if (rule.sleeve && rule.sleeve !== sleeve) return false;
    return true;
  }

  function findRule(rules, component, app, category, size, sleeve, materialGroup) {
    const found = (rules || []).filter(r => matchesRule(r, component, app, category, size, sleeve, materialGroup));
    found.sort((a, b) => {
      const score = r => [r.application_type, r.material_group, r.category, r.size, r.sleeve].filter(Boolean).length;
      const diff = score(b) - score(a);
      if (diff) return diff;
      return String(b.updated_at || b.created_at || '').localeCompare(String(a.updated_at || a.created_at || ''));
    });
    return found[0] || null;
  }

  function findConsumption(consumptions, materialId, category, size, sleeve) {
    return (consumptions || []).find(c =>
      c.active !== false &&
      String(c.material_id) === String(materialId) &&
      c.category === category &&
      c.size === size &&
      c.sleeve === sleeve &&
      (!c.product_group || c.product_group === 'Kaos')
    ) || null;
  }

  function matchingExtraRules(rules, basis, app, materialGroup) {
    return (rules || []).filter(r => {
      if (r.active === false || r.cost_component !== 'bahan_tambahan') return false;
      if ((r.rate_basis || 'per_piece') !== basis) return false;
      if (r.product_group && r.product_group !== 'Kaos') return false;
      if (r.application_type && r.application_type !== app) return false;
      if (r.material_group && normalizeMaterialGroup(r.material_group) !== materialGroup) return false;
      if (r.category || r.size || r.sleeve) return false;
      return true;
    });
  }

  function normalizeDtfDesigns(item) {
    const designs = item.dtf_designs || item.dtfDesigns || [];
    if (!Array.isArray(designs)) return [];
    return designs.map((design, index) => ({
      position: String(design.position || design.name || ('Posisi ' + (index + 1))).trim(),
      width_cm: num(design.width_cm ?? design.width),
      height_cm: num(design.height_cm ?? design.height)
    })).filter(d => d.width_cm > 0 && d.height_cm > 0);
  }

  function calculateOrder(input) {
    const order = input.order || {};
    const items = Array.isArray(input.items) ? input.items : [];
    const materials = Array.isArray(input.materials) ? input.materials : [];
    const consumptions = Array.isArray(input.consumptions) ? input.consumptions : [];
    const rules = Array.isArray(input.rules) ? input.rules : [];
    const dtfMaster = input.dtfMaster || input.dtf_master || null;
    const calculatedAt = input.calculatedAt || new Date().toISOString();
    const calculatedBy = input.calculatedBy || null;
    const materialId = order.materialId || order.material_id || null;
    const fabricSource = String(order.fabricSource || order.fabric_source || 'ONPOINT').toUpperCase();
    const vendorProcess = String(order.vendorProcess || order.vendor_process || (order.printProcess === 'VENDOR_SUBLIMATION' ? 'SUBLIMATION' : '')).toUpperCase();
    const vendorCostTotal = Math.max(0, num(order.vendorCostTotal ?? order.vendor_cost_total));
    const sewingProcess = String(order.sewingProcess || order.sewing_process || 'INTERNAL').toUpperCase();
    const sewingRequired = sewingProcess !== 'NONE';
    const externalFabric = fabricSource === 'BAWA_SENDIRI' || fabricSource === 'BELI_VENDOR' || fabricSource === 'MAKLON';
    const vendorSublimation = vendorProcess === 'SUBLIMATION';
    const material = materialId ? materials.find(m => String(m.material_id) === String(materialId)) : null;
    const app = normalizeApplication(order.sablon || order.application_type || order.applicationType);
    const group = normalizeMaterialGroup(
      order.materialGroupSnapshot || order.material_group_snapshot ||
      material?.material_group || material?.material_name || ''
    );
    const noFabric = !materialId && /tanpa kain|bawa sendiri/i.test(String(order.kain || ''));
    const missing = [];
    const totalQty = items.reduce((sum, item) => sum + Math.max(0, Math.floor(num(item.qty))), 0);
    const perOrderExtras = matchingExtraRules(rules, 'per_order', app, group);
    const perOrderPacking = input.perOrderCostTotal != null
      ? Math.max(0, num(input.perOrderCostTotal))
      : perOrderExtras.reduce((sum, r) => sum + Math.max(0, num(r.rate_amount)), 0);
    const perPieceExtras = matchingExtraRules(rules, 'per_piece', app, group);
    const perKgExtras = matchingExtraRules(rules, 'per_kg', app, group);
    const perPiecePacking = perPieceExtras.reduce((sum, r) => sum + Math.max(0, num(r.rate_amount)), 0);
    const perKgPackingRate = perKgExtras.reduce((sum, r) => sum + Math.max(0, num(r.rate_amount)), 0);
    const perOrderAllocationQty = input.perOrderAllocationQty != null
      ? Math.max(0, num(input.perOrderAllocationQty))
      : totalQty;
    const perOrderPackingPerPiece = perOrderAllocationQty > 0 ? perOrderPacking / perOrderAllocationQty : 0;

    if (!items.length) missing.push('Item order belum tersedia.');
    if (!app) missing.push('Jenis aplikasi/sablon belum ditentukan.');
    if (sewingRequired && !group) missing.push('Kelompok bahan belum dapat ditentukan (Cotton/Poliester/Jersey) untuk pekerjaan jahit.');
    if (materialId && !material) missing.push('Bahan order tidak ditemukan di Master Harga Bahan.');
    if (!materialId && !noFabric && !externalFabric) missing.push('Order belum terhubung ke Master Harga Bahan.');
    if ((fabricSource === 'BELI_VENDOR' || fabricSource === 'MAKLON') && vendorCostTotal <= 0) missing.push('Total biaya vendor wajib diisi untuk sumber bahan vendor/maklon.');

    if (app === 'Sablon DTF') {
      if (!dtfMaster || dtfMaster.active === false) {
        missing.push('Master DTF maklon belum tersedia atau tidak aktif.');
      } else {
        if (num(dtfMaster.price_per_meter) < 0 || num(dtfMaster.roll_width_cm) <= 0 ||
            num(dtfMaster.efficiency_percent) <= 0 || num(dtfMaster.efficiency_percent) > 100) {
          missing.push('Parameter harga, lebar roll, atau efisiensi DTF tidak valid.');
        }
      }
    }

    const snapshots = [];
    const totals = { fabric: 0, print: 0, sew: 0, pack: 0, overhead: 0, finishing: 0, accessories: 0, total: 0 };

    items.forEach((item, index) => {
      const qty = Math.max(0, Math.floor(num(item.qty)));
      const category = String(item.category || 'Dewasa').trim();
      const size = String(item.size || '').trim();
      const sleeve = String(item.sleeve || 'Pendek').trim();
      const itemLabel = category + ' ' + (size || '(ukuran kosong)') + ' / ' + sleeve;
      let fabricKg = 0;
      let fabricPrice = 0;
      let fabricWaste = 0;
      let fabricCost = 0;

      if (qty > 0 && materialId && !externalFabric) {
        const consumption = findConsumption(consumptions, materialId, category, size, sleeve);
        if (!consumption) {
          missing.push(itemLabel + ': konsumsi kain per ukuran belum diatur.');
        } else {
          fabricKg = Math.max(0, num(consumption.kg_per_piece));
          fabricPrice = order.fabricPricePerKgSnapshot != null
            ? Math.max(0, num(order.fabricPricePerKgSnapshot))
            : order.fabric_price_per_kg_snapshot != null
              ? Math.max(0, num(order.fabric_price_per_kg_snapshot))
              : Math.max(0, num(material?.price_per_kg));
          fabricWaste = order.fabricWastePercentSnapshot != null
            ? Math.max(0, num(order.fabricWastePercentSnapshot))
            : order.fabric_waste_percent_snapshot != null
              ? Math.max(0, num(order.fabric_waste_percent_snapshot))
              : Math.max(0, num(material?.waste_percent));
          fabricCost = fabricKg * fabricPrice * (1 + fabricWaste / 100);
        }
      } else if (qty > 0 && !materialId && !noFabric && !externalFabric) {
        missing.push(itemLabel + ': bahan kain tidak terhubung ke Master Harga Bahan.');
      }

      const sewRule = sewingRequired && group ? findRule(rules, 'jahit', app, category, size, sleeve, group) : null;
      if (qty > 0 && sewingRequired && !sewRule) {
        missing.push(itemLabel + ': tarif jahit untuk bahan ' + (group || 'yang dipilih') + ' belum diatur.');
      }
      const sewCost = sewRule ? Math.max(0, num(sewRule.rate_amount)) : 0;

      const appRule = vendorSublimation ? null : findRule(rules, 'aplikasi', app, category, size, sleeve, group);
      if (qty > 0 && app === 'Sablon Plastisol' && !appRule) {
        missing.push(itemLabel + ': tarif aplikasi Plastisol belum diatur.');
      }
      if (qty > 0 && app === 'Bordir' && !appRule) {
        missing.push(itemLabel + ': tarif Bordir belum diatur. Tambahkan tarif di Master HPP.');
      }
      const appCost = appRule ? Math.max(0, num(appRule.rate_amount)) : 0;

      const dtfDesigns = app === 'Sablon DTF' ? normalizeDtfDesigns(item) : [];
      const dtfArea = dtfDesigns.reduce((sum, d) => sum + d.width_cm * d.height_cm, 0);
      if (qty > 0 && app === 'Sablon DTF' && dtfDesigns.length === 0) {
        missing.push(itemLabel + ': ukuran desain DTF (lebar dan tinggi) belum diisi.');
      }
      const dtfWidth = app === 'Sablon DTF' ? num(dtfMaster?.roll_width_cm) : 0;
      const dtfPrice = app === 'Sablon DTF' ? num(dtfMaster?.price_per_meter) : 0;
      const dtfEfficiency = app === 'Sablon DTF' ? num(dtfMaster?.efficiency_percent) : 0;
      const dtfFilmLength = dtfWidth > 0 && dtfEfficiency > 0
        ? dtfArea / (dtfWidth * 100 * (dtfEfficiency / 100))
        : 0;
      const dtfCost = dtfFilmLength * dtfPrice;

      const overheadRule = findRule(rules, 'overhead', app, category, size, sleeve, group);
      const finishingRule = findRule(rules, 'finishing', app, category, size, sleeve, group);
      const accessoriesRule = findRule(rules, 'aksesoris', app, category, size, sleeve, group);
      const overheadCost = overheadRule ? Math.max(0, num(overheadRule.rate_amount)) : 0;
      const finishingCost = finishingRule ? Math.max(0, num(finishingRule.rate_amount)) : 0;
      const accessoriesCost = accessoriesRule ? Math.max(0, num(accessoriesRule.rate_amount)) : 0;
      const perKgPacking = fabricKg * perKgPackingRate;
      const packingCost = perPiecePacking + perKgPacking + perOrderPackingPerPiece;
      const vendorCostPerPiece = totalQty > 0 ? vendorCostTotal / totalQty : 0;
      const unitHpp = fabricCost + vendorCostPerPiece + sewCost + appCost + dtfCost + packingCost + overheadCost + finishingCost + accessoriesCost;

      snapshots.push({
        order_id: String(order.id || order.order_id || ''),
        item_id: String(item.item_id || item.itemId || (String(order.id || order.order_id || '') + '-ITEM-' + (index + 1))),
        category, size, sleeve, qty,
        material_id: materialId || null,
        material_name_snapshot: String(order.kain || material?.material_name || (noFabric ? 'Tanpa Kain (Bawa Sendiri)' : '')),
        fabric_kg_per_piece: fabricKg,
        fabric_price_per_kg: fabricPrice,
        fabric_waste_percent: fabricWaste,
        fabric_cost_per_piece: fabricCost,
        vendor_process_snapshot: vendorProcess || null,
        vendor_cost_per_piece: vendorCostPerPiece,
        vendor_cost_total_snapshot: vendorCostTotal,
        fabric_source_snapshot: fabricSource,
        external_fabric_cost_mode: fabricSource === 'BAWA_SENDIRI' ? 'CUSTOMER_SUPPLIED' : (externalFabric ? 'VENDOR_TOTAL' : 'MASTER_PRICE_PER_KG'),
        cut_cost_per_piece: 0,
        sew_cost_per_piece: sewCost,
        application_type: app,
        application_cost_per_piece: appCost,
        dtf_designs_snapshot: dtfDesigns,
        dtf_total_area_cm2: dtfArea,
        dtf_roll_width_cm: app === 'Sablon DTF' ? dtfWidth : null,
        dtf_price_per_meter: app === 'Sablon DTF' ? dtfPrice : null,
        dtf_efficiency_percent: app === 'Sablon DTF' ? dtfEfficiency : null,
        dtf_film_length_meter: dtfFilmLength,
        dtf_cost_per_piece: dtfCost,
        packing_cost_per_piece: packingCost,
        packing_cost_before_per_order_per_piece: perPiecePacking + perKgPacking,
        per_order_cost_total: perOrderPacking,
        per_order_allocation_per_piece: perOrderPackingPerPiece,
        unit_hpp_before_per_order: unitHpp - perOrderPackingPerPiece,
        overhead_cost_per_piece: overheadCost,
        finishing_cost_per_piece: finishingCost,
        accessories_cost_per_piece: accessoriesCost,
        total_unit_hpp: unitHpp,
        total_hpp: unitHpp * qty,
        calculation_version: VERSION,
        calculated_at: calculatedAt,
        calculated_by: calculatedBy
      });

      totals.fabric += (fabricCost + vendorCostPerPiece) * qty;
      totals.print += (appCost + dtfCost) * qty;
      totals.sew += sewCost * qty;
      totals.pack += packingCost * qty;
      totals.overhead += overheadCost * qty;
      totals.finishing += finishingCost * qty;
      totals.accessories += accessoriesCost * qty;
      totals.total += unitHpp * qty;
    });

    const uniqueMissing = [...new Set(missing)];
    const complete = uniqueMissing.length === 0;
    return {
      complete,
      missingInputs: uniqueMissing,
      snapshots: complete ? snapshots : [],
      totalQty,
      totals: complete ? totals : { fabric: 0, print: 0, sew: 0, pack: 0, overhead: 0, finishing: 0, accessories: 0, total: 0 },
      version: VERSION
    };
  }

  function calculateProjectOrder(input) {
    const source = input || {};
    const order = source.order || {};
    const products = Array.isArray(source.products) ? source.products : [];
    const materials = Array.isArray(source.materials) ? source.materials : [];
    const rules = Array.isArray(source.rules) ? source.rules : [];
    const totalQty = products.reduce((sum, product) =>
      sum + (Array.isArray(product.sizes) ? product.sizes : []).reduce((sub, size) => sub + Math.max(0, Math.floor(num(size.qty))), 0), 0);
    const missing = [];
    if (!products.length) missing.push('Project Order belum memiliki produk.');
    if (totalQty <= 0) missing.push('Total qty Project Order harus lebih dari 0.');

    const prepared = products.map((product, productIndex) => {
      const fabric = product.fabric || product.kain || '';
      const materialId = product.materialId || product.material_id ||
        (materials.find(m => norm(m.material_id) === norm(fabric) || norm(m.material_name) === norm(fabric)) || {}).material_id || null;
      const app = product.printMethod || product.print_method || '';
      const group = product.materialGroupSnapshot || product.material_group_snapshot || fabric;
      const sizes = (product.sizes || []).map((size, sizeIndex) => ({
        ...size,
        item_id: String(size.id || size.product_size_id || (product.id || product.product_id || ('PRODUCT-' + (productIndex + 1))) + '-SIZE-' + (sizeIndex + 1)),
        category: size.category || 'Dewasa',
        size: size.size || '',
        sleeve: size.sleeve || 'Pendek',
        qty: size.qty,
        bonus: size.bonus === true || size.bonus === 'true',
        dtfDesigns: size.dtfDesigns || size.dtf_designs || product.dtfDesigns || product.dtf_designs || []
      }));
      if (!materialId && !/tanpa kain|bawa sendiri/i.test(String(fabric))) {
        missing.push((product.name || product.product_name || ('Produk ' + (productIndex + 1))) + ': pilih bahan dari Master Harga Bahan agar konsumsi kain per ukuran dapat dihitung.');
      }
      return {
        product,
        materialId,
        sizes,
        order: {
          ...order,
          id: order.id || order.order_id,
          materialId,
          kain: fabric,
          materialGroupSnapshot: group,
          fabricPricePerKgSnapshot: product.fabricPricePerKgSnapshot ?? product.fabric_price_per_kg_snapshot ?? order.fabricPricePerKgSnapshot,
          fabricWastePercentSnapshot: product.fabricWastePercentSnapshot ?? product.fabric_waste_percent_snapshot ?? order.fabricWastePercentSnapshot,
          sablon: app
        }
      };
    });

    // One shared per-order charge is counted once even when several products
    // match the same generic rule (e.g. one shopping bag charge per project).
    const sharedRules = new Map();
    prepared.forEach(({ order: productOrder }) => {
      const app = normalizeApplication(productOrder.sablon);
      const material = materials.find(m => String(m.material_id) === String(productOrder.materialId));
      const group = normalizeMaterialGroup(productOrder.materialGroupSnapshot || material?.material_group || material?.material_name || '');
      matchingExtraRules(rules, 'per_order', app, group).forEach(rule => {
        const key = [
          rule.cost_rule_id || rule.rule_id || rule.cost_label || '',
          rule.cost_component || '',
          rule.application_type || '',
          rule.material_group || '',
          num(rule.rate_amount)
        ].join('|');
        if (!sharedRules.has(key)) sharedRules.set(key, rule);
      });
    });
    const sharedPerOrderCost = [...sharedRules.values()].reduce((sum, rule) => sum + Math.max(0, num(rule.rate_amount)), 0);

    const snapshots = [];
    const totals = { fabric: 0, print: 0, sew: 0, pack: 0, overhead: 0, finishing: 0, accessories: 0, total: 0 };
    prepared.forEach(({ product, order: productOrder, sizes }, productIndex) => {
      const result = calculateOrder({
        ...source,
        order: productOrder,
        items: sizes,
        perOrderCostTotal: sharedPerOrderCost,
        perOrderAllocationQty: totalQty
      });
      result.snapshots.forEach(snapshot => snapshots.push({
        ...snapshot,
        product_id: String(product.id || product.product_id || ''),
        product_name_snapshot: String(product.name || product.product_name || ''),
        product_size_id: snapshot.item_id
      }));
      Object.keys(totals).forEach(key => { totals[key] += num(result.totals[key]); });
      missing.push(...result.missingInputs.map(message =>
        (product.name || product.product_name || ('Produk ' + (productIndex + 1))) + ': ' + message
      ));
    });
    const uniqueMissing = [...new Set(missing)];
    return {
      complete: uniqueMissing.length === 0,
      missingInputs: uniqueMissing,
      snapshots: uniqueMissing.length ? [] : snapshots,
      totalQty,
      totals: uniqueMissing.length ? { fabric: 0, print: 0, sew: 0, pack: 0, overhead: 0, finishing: 0, accessories: 0, total: 0 } : totals,
      perOrderCostTotal: sharedPerOrderCost,
      version: VERSION
    };
  }

  async function loadConfiguration(client) {
    const [m, c, r, d] = await Promise.all([
      client.from('hpp_material_rates').select('*'),
      client.from('hpp_size_consumption').select('*'),
      client.from('hpp_cost_rules').select('*'),
      client.from('hpp_dtf_master').select('*').maybeSingle()
    ]);
    const error = m.error || c.error || r.error || d.error;
    if (error) throw error;
    return {
      materials: m.data || [],
      consumptions: c.data || [],
      rules: r.data || [],
      dtfMaster: d.data || null
    };
  }

  async function calculateProjectOrderWithClient(client, order, products, options) {
    const config = await loadConfiguration(client);
    return calculateProjectOrder({ ...(options || {}), order, products, ...config });
  }

  async function calculateWithClient(client, order, items, options) {
    const config = await loadConfiguration(client);
    return calculateOrder({ ...(options || {}), order, items, ...config });
  }

  return {
    VERSION,
    normalizeMaterialGroup,
    normalizeApplication,
    normalizeDtfDesigns,
    calculateOrder,
    calculateProjectOrder,
    calculateProjectOrderWithClient,
    loadConfiguration,
    calculateWithClient
  };
});
