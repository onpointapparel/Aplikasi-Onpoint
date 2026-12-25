-- A client visit/drop-off is one deposit header with many size/product item rows.
-- All validation happens before writes; PostgreSQL transaction semantics keep the batch atomic.
CREATE OR REPLACE FUNCTION public.community_add_deposit_batch_with_hpp(
  p_project_id uuid,
  p_deposit_date date,
  p_product_name text,
  p_fabric_name text,
  p_application_type text,
  p_items jsonb
) RETURNS uuid
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_deposit_id uuid; v_code text; v_item jsonb;
  v_category text; v_size text; v_sleeve text;
  v_quantity integer; v_unit_price numeric; v_is_bonus boolean;
  v_dtf_designs jsonb; v_hpp_snapshot jsonb; v_size_label text;
  v_item_count integer;
BEGIN
  IF public.community_current_role() NOT IN ('owner','cs') THEN RAISE EXCEPTION 'Akses ditolak.'; END IF;
  IF coalesce(trim(p_product_name),'') = '' THEN RAISE EXCEPTION 'Nama produk wajib diisi.'; END IF;
  IF coalesce(trim(p_fabric_name),'') = '' THEN RAISE EXCEPTION 'Bahan wajib dipilih.'; END IF;
  IF coalesce(p_application_type,'') NOT IN ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') THEN RAISE EXCEPTION 'Jenis aplikasi/produksi wajib dipilih.'; END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Rincian setoran harus berupa daftar ukuran.'; END IF;
  v_item_count := jsonb_array_length(p_items);
  IF v_item_count < 1 OR v_item_count > 200 THEN RAISE EXCEPTION 'Setoran harus memiliki 1 sampai 200 rincian ukuran.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.community_projects WHERE project_id=p_project_id AND status <> 'CLOSED' AND deleted_at IS NULL AND tenant_id=public.app_current_tenant_id()) THEN
    RAISE EXCEPTION 'Proyek tidak ditemukan, sudah ditutup, atau diarsipkan.';
  END IF;
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
    v_category:=coalesce(v_item->>'category',''); v_size:=coalesce(v_item->>'size',''); v_sleeve:=coalesce(v_item->>'sleeve','');
    v_quantity:=(v_item->>'quantity')::integer; v_unit_price:=(v_item->>'unit_price')::numeric;
    v_is_bonus:=coalesce((v_item->>'is_bonus')::boolean,false);
    v_dtf_designs:=coalesce(v_item->'dtf_designs','[]'::jsonb); v_hpp_snapshot:=coalesce(v_item->'hpp_snapshot','{}'::jsonb);
    IF v_category NOT IN ('Bayi','Anak-anak','Dewasa') THEN RAISE EXCEPTION 'Kategori ukuran tidak valid.'; END IF;
    IF v_sleeve NOT IN ('Pendek','3/4','Panjang') THEN RAISE EXCEPTION 'Jenis lengan tidak valid.'; END IF;
    IF v_size='' OR v_quantity IS NULL OR v_quantity<=0 OR v_unit_price IS NULL OR v_unit_price<0 THEN RAISE EXCEPTION 'Ukuran, qty, atau harga tidak valid.'; END IF;
    IF v_is_bonus AND v_unit_price<>0 THEN RAISE EXCEPTION 'Item bonus harus memiliki harga jual Rp0.'; END IF;
    IF jsonb_typeof(v_dtf_designs) IS DISTINCT FROM 'array' OR jsonb_typeof(v_hpp_snapshot) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Data desain DTF atau snapshot HPP tidak valid.'; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_dtf_designs) d WHERE coalesce(nullif(d->>'width_cm','')::numeric,0)<=0 OR coalesce(nullif(d->>'height_cm','')::numeric,0)<=0) THEN RAISE EXCEPTION 'Dimensi desain DTF harus lebih besar dari nol.'; END IF;
    IF p_application_type='Sablon DTF' AND coalesce((v_hpp_snapshot->>'complete')::boolean,false) AND jsonb_array_length(v_dtf_designs)=0 THEN RAISE EXCEPTION 'Snapshot HPP DTF lengkap harus menyertakan ukuran desain.'; END IF;
  END LOOP;
  v_code:='SET-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  INSERT INTO public.community_deposits(project_id,deposit_code,deposit_date) VALUES(p_project_id,v_code,coalesce(p_deposit_date,current_date)) RETURNING deposit_id INTO v_deposit_id;
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
    v_category:=trim(v_item->>'category'); v_size:=trim(v_item->>'size'); v_sleeve:=trim(v_item->>'sleeve');
    v_quantity:=(v_item->>'quantity')::integer; v_unit_price:=(v_item->>'unit_price')::numeric;
    v_is_bonus:=coalesce((v_item->>'is_bonus')::boolean,false);
    v_dtf_designs:=coalesce(v_item->'dtf_designs','[]'::jsonb); v_hpp_snapshot:=coalesce(v_item->'hpp_snapshot','{}'::jsonb);
    v_size_label:=v_category||' / Lengan '||v_sleeve||' / '||v_size||CASE WHEN v_is_bonus THEN ' / BONUS' ELSE '' END;
    INSERT INTO public.community_deposit_items(deposit_id,product_name,fabric_name,size_label,quantity,unit_price,application_type,category,size,sleeve,is_bonus,dtf_designs,hpp_snapshot)
    VALUES(v_deposit_id,trim(p_product_name),trim(p_fabric_name),v_size_label,v_quantity,CASE WHEN v_is_bonus THEN 0 ELSE v_unit_price END,p_application_type,v_category,v_size,v_sleeve,v_is_bonus,v_dtf_designs,v_hpp_snapshot);
  END LOOP;
  RETURN v_deposit_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.community_add_deposit_batch_with_hpp(uuid,date,text,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.community_add_deposit_batch_with_hpp(uuid,date,text,text,text,jsonb) TO authenticated;
