-- 28_速度與防呆.sql
-- 給「資料變多」和「放進手機 app」做準備，2026-12-24 審核後的修正。需先執行過 20~27。貼到 Supabase SQL Editor 按 Run，可重複執行。
-- 1. 速度：權限規則改寫（誰看得到什麼不變），缺失、照片變多也不會越來越慢。
-- 2. 重複送出：網路不穩重按時，同一筆缺失、同一張照片只會存一次。
-- 3. 位置檢查：棟、樓、戶、平面圖、缺失內容要互相對得上；空間、工項、缺失內容必填。
-- 4. 客戶簽名：待簽認才能簽；簽名中途失敗留下的圖，不會被當成「已簽過」。
-- 5. 後台「合併」改成一次完成，已結案的缺失也能改掛。
-- 6. 刪除缺失、報告時，照片和 PDF 檔案也能一起刪掉。

-- 整支一次完成：中間有錯就全部退回；等別人存檔最多等 5 秒，等不到會報錯，再按一次 Run 即可
begin;
set local lock_timeout = '5s';

-- ---------- 小函式 ----------
create or replace function public.my_site_ids() returns bigint[]        -- 目前帳號可用的案場
language sql stable security definer set search_path = public as $$
  select case when public.is_admin() then array(select id from public.sites)
              when public.is_active_user() then array(select site_id from public.user_sites where user_id = auth.uid())
              else '{}'::bigint[] end
$$;
create or replace function public.my_vendor_ids() returns bigint[]      -- 廠商帳號代表的公司（主要＋其他公司名）
language sql stable security definer set search_path = public as $$
  select array(select p.vendor_id from public.profiles p where p.id = auth.uid() and p.active and p.role = 'vendor' and p.vendor_id is not null
               union select uv.vendor_id from public.user_vendors uv join public.profiles p on p.id = uv.user_id
                     where p.id = auth.uid() and p.active and p.role = 'vendor')
$$;
create or replace function public.bld_site(bid bigint) returns bigint
language sql stable security definer set search_path = public as $$ select site_id from public.buildings where id = bid $$;
create or replace function public.plan_site(pid bigint) returns bigint
language sql stable security definer set search_path = public as $$
  select b.site_id from public.plans p join public.units u on u.id = p.unit_id join public.buildings b on b.id = u.building_id where p.id = pid
$$;
create or replace function public.photo_defect_id(name text) returns bigint   -- 照片路徑「缺失編號/檔名」→ 缺失編號
language sql immutable as $$
  select case when split_part(name, '/', 1) ~ '^[0-9]{1,18}$' then split_part(name, '/', 1)::bigint end
$$;
create or replace function public.photo_has_row(pname text) returns boolean   -- 這個檔案有沒有照片紀錄（含已標記刪除的）
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.defect_photos where path = pname)
$$;
create or replace function public.can_clean_photo(pname text) returns boolean -- 缺失已刪除留下的檔案：總管理者，或那個案場的案管理者可以清
language sql stable security definer set search_path = public as $$
  select not public.photo_has_row(pname) and not exists (select 1 from public.defects where id = public.photo_defect_id(pname))
     and (public.is_admin() or exists (select 1 from public.defect_logs g where g.defect_id = public.photo_defect_id(pname) and g.action = '刪除'
                                       and public.is_site_admin((g.changes ->> 'site_id')::bigint)))
$$;
revoke all on function public.my_site_ids(), public.my_vendor_ids(), public.bld_site(bigint), public.plan_site(bigint),
  public.photo_defect_id(text), public.photo_has_row(text), public.can_clean_photo(text) from public, anon;
grant execute on function public.my_site_ids(), public.my_vendor_ids(), public.bld_site(bigint), public.plan_site(bigint),
  public.photo_defect_id(text), public.photo_has_row(text), public.can_clean_photo(text) to authenticated;
revoke all on function public.copy_site_lists(bigint, bigint) from public, anon, authenticated;

create index if not exists defects_site_idx on public.defects (site_id, id);
create index if not exists defect_photos_path_idx on public.defect_photos (path);

-- ---------- 缺失 ----------
drop policy if exists defects_read on public.defects;
drop policy if exists defects_update on public.defects;
create policy defects_read on public.defects for select to authenticated
  using (site_id = any((select public.my_site_ids())::bigint[])
         and ((select public.is_staff()) or fix_vendor_id = any((select public.my_vendor_ids())::bigint[])));
create policy defects_update on public.defects for update to authenticated
  using (site_id = any((select public.my_site_ids())::bigint[])
         and ((select public.is_staff()) or fix_vendor_id = any((select public.my_vendor_ids())::bigint[])))
  with check (site_id = any((select public.my_site_ids())::bigint[])
         and ((select public.is_staff()) or fix_vendor_id = any((select public.my_vendor_ids())::bigint[])));

-- ---------- 清單與現場結構：讀取一次算好可用案場；寫入規則拆成新增／修改／刪除，讀取時不用再逐列檢查 ----------
do $$
declare r record; rd text; wr text; c text;
begin
  for r in select * from (values
    ('inspect_types','site_id'), ('categories','site_id'), ('repair_methods','site_id'), ('spaces','site_id'), ('items','site_id'),
    ('category_vendors','site_id'), ('buildings','site_id'), ('units','public.bld_site(building_id)'),
    ('unit_spaces','public.unit_site(unit_id)'), ('plans','public.unit_site(unit_id)'), ('plan_spaces','public.plan_site(plan_id)')) v(t, s) loop
    rd := format('%s = any((select public.my_site_ids())::bigint[])', r.s); wr := format('public.is_site_admin(%s)', r.s);
    foreach c in array array['_read','_write','_ins','_upd','_del'] loop execute format('drop policy if exists %I on public.%I', r.t || c, r.t); end loop;
    execute format('create policy %I on public.%I for select to authenticated using (%s)', r.t || '_read', r.t, rd);
    execute format('create policy %I on public.%I for insert to authenticated with check (%s)', r.t || '_ins', r.t, wr);
    execute format('create policy %I on public.%I for update to authenticated using (%s) with check (%s)', r.t || '_upd', r.t, wr, wr);
    execute format('create policy %I on public.%I for delete to authenticated using (%s)', r.t || '_del', r.t, wr);
  end loop;
end $$;

-- ---------- 照片檔案 ----------
drop policy if exists storage_photos_read on storage.objects;
create policy storage_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'photos' and (public.can_see_defect(public.photo_defect_id(name))
         or (owner = (select auth.uid()) and (select public.is_active_user()) and not public.photo_has_row(name))
         or public.can_clean_photo(name)));
drop policy if exists storage_photos_insert on storage.objects;
create policy storage_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and public.can_see_defect(public.photo_defect_id(name)));
drop policy if exists storage_photos_delete on storage.objects;      -- 有紀錄的檔案一律不能刪
create policy storage_photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (select public.is_active_user()) and not public.photo_has_row(name)
         and (owner = (select auth.uid()) or public.can_clean_photo(name)
              or public.is_site_admin((select site_id from public.defects where id = public.photo_defect_id(name)))));
-- 只收照片、單張 10MB 以內（網頁壓縮後約 0.3MB；擋手機 app 直接傳原始大檔）
do $$ begin
  update storage.buckets set file_size_limit = 10485760, allowed_mime_types = array['image/jpeg','image/png','image/webp'] where id = 'photos';
exception when undefined_column then null; end $$;

-- ---------- 照片紀錄 ----------
drop policy if exists photos_insert on public.defect_photos;
create policy photos_insert on public.defect_photos for insert to authenticated
  with check (created_by = auth.uid() and path like defect_id::text || '/%' and public.can_see_defect(defect_id)
              and (public.is_staff() or kind = 'after'));
drop policy if exists photos_update on public.defect_photos;
create policy photos_update on public.defect_photos for update to authenticated
  using (public.can_see_defect(defect_id) and (created_by = auth.uid() or public.is_site_admin((select site_id from public.defects where id = defect_id))))
  with check (public.can_see_defect(defect_id) and (created_by = auth.uid() or public.is_site_admin((select site_id from public.defects where id = defect_id))));

-- 同一個檔案只能有一筆照片紀錄：先把以前重複送出的標成已刪除（留最早那筆），再加唯一規則
update public.defect_photos p set deleted_at = now()
 where p.deleted_at is null and exists (select 1 from public.defect_photos o where o.path = p.path and o.id < p.id and o.deleted_at is null);
create unique index if not exists defect_photos_path_key on public.defect_photos (path) where deleted_at is null;

create or replace function public.lock_closed_photo() returns trigger
language plpgsql security definer set search_path = public as $$
declare did bigint := coalesce(new.defect_id, old.defect_id); st text;
begin
  if auth.uid() is null then return coalesce(new, old); end if;
  select status into st from public.defects where id = did;
  if st = 'closed' then raise exception '已結案的缺失不能新增或刪除照片'; end if;
  if tg_op = 'INSERT' then
    new.deleted_at := null; new.deleted_by := null; new.created_at := now();
    if new.kind = 'sign' and st <> 'signing' then raise exception '「待簽認」的缺失才能簽名，請重新整理再試'; end if;
    if not exists (select 1 from storage.objects where bucket_id = 'photos' and name = new.path) then
      raise exception '照片檔案還沒上傳完成，請再按一次儲存';
    end if;
  end if;
  return coalesce(new, old);
end $$;

-- ---------- 報告 ----------
drop policy if exists report_jobs_delete on public.report_jobs;
create policy report_jobs_delete on public.report_jobs for delete to authenticated
  using (public.has_site(site_id) and public.is_staff() and (public.is_site_admin(site_id) or created_by = auth.uid()));
create or replace function public.can_delete_report(folder text) returns boolean   -- 能刪這份報告的人，就能刪它的 PDF 和裁好的照片
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.report_jobs j where split_part(j.path, '/', 1) = folder and public.has_site(j.site_id) and public.is_staff()
                 and (public.is_site_admin(j.site_id) or j.created_by = auth.uid()))
$$;
revoke all on function public.can_delete_report(text) from public, anon;
grant execute on function public.can_delete_report(text) to authenticated;
drop policy if exists storage_reports_delete on storage.objects;
create policy storage_reports_delete on storage.objects for delete to authenticated
  using (bucket_id = 'reports' and (select public.is_active_user())
         and (public.is_admin() or owner = auth.uid() or public.can_delete_report(split_part(name, '/', 1))));

-- ---------- 缺失：重複送出、位置與必填檢查 ----------
alter table public.defects add column if not exists client_id uuid;       -- 手機產生的編號；同一筆重送只會存一次
create unique index if not exists defects_client_id_key on public.defects (client_id);

create or replace function public.check_defect_site() returns trigger
language plpgsql security definer set search_path = public as $$
declare ins boolean := tg_op = 'INSERT';
begin
  if auth.uid() is null or current_setting('app.list_merge', true) = 'on' then return new; end if;   -- 後台合併時逐筆檢查略過（合併函式自己檢查過了）
  if (new.inspect_type_id is not null and not exists (select 1 from public.inspect_types where id = new.inspect_type_id and site_id = new.site_id))
     or (new.space_id is not null and not exists (select 1 from public.spaces where id = new.space_id and site_id = new.site_id))
     or (new.category_id is not null and not exists (select 1 from public.categories where id = new.category_id and site_id = new.site_id))
     or (new.item_id is not null and not exists (select 1 from public.items where id = new.item_id and site_id = new.site_id))
     or (new.repair_method_id is not null and not exists (select 1 from public.repair_methods where id = new.repair_method_id and site_id = new.site_id)) then
    raise exception '選的項目不屬於這個案場，請重新整理頁面再選一次';
  end if;
  if ins then
    if new.space_id is null or new.category_id is null or new.item_id is null then raise exception '請選好空間、工項、缺失內容'; end if;
    if not exists (select 1 from public.buildings b join public.units u on u.building_id = b.id
                   where b.id = new.building_id and b.site_id = new.site_id and u.id = new.unit_id and new.floor = any(b.floors)
                     and (coalesce(array_length(u.floors, 1), 0) = 0 or new.floor = any(u.floors))) then
      raise exception '棟別、樓層、戶別對不起來，請重新整理頁面再選一次';
    end if;
  end if;
  if new.item_id is not null and (ins or new.item_id is distinct from old.item_id or new.category_id is distinct from old.category_id)
     and not exists (select 1 from public.items where id = new.item_id and category_id = new.category_id) then
    raise exception '缺失內容不屬於所選的工項，請重新選一次';
  end if;
  if new.plan_id is not null and (ins or new.plan_id is distinct from old.plan_id)
     and not exists (select 1 from public.plans where id = new.plan_id and unit_id = new.unit_id) then
    raise exception '平面圖不是這一戶的，請重新整理頁面再標一次位置';
  end if;
  if (ins or new.x is distinct from old.x or new.y is distinct from old.y) and (new.x not between 0 and 1 or new.y not between 0 and 1) then
    raise exception '圖上位置超出平面圖範圍，請重新標一次';
  end if;
  return new;
end $$;

-- ---------- 狀態檢查（同 27，差別：簽認欄位只有簽名結案能寫、台灣日期、合併放行、廠商用角色判斷） ----------
create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); outside boolean := not public.is_staff();   -- 不是內部人員（廠商帳號）
        fd date; st text; sign boolean; signed boolean; sn text; sd date;
        tw date := (now() at time zone 'Asia/Taipei')::date;                 -- 台灣日期（資料庫時鐘是 UTC，早上 8 點前會差一天）
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查
  if current_setting('app.list_merge', true) = 'on' then return new; end if;   -- 後台「合併」：只改掛清單，不動狀態和修改時間

  if tg_op = 'INSERT' then
    if outside then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if outside then
    if new.status is distinct from old.status and not (old.status = 'todo' and new.status = 'fixed') then
      raise exception '廠商帳號只能回報修繕完成';
    end if;
    fd := new.fixed_date; st := new.status;
    new := old; new.fixed_date := fd; new.status := st;
  end if;

  -- 不能改的欄位：建立者、建立時間、案場／檢查類型／棟／樓／戶
  new.created_by := old.created_by; new.created_at := old.created_at;
  new.site_id := old.site_id; new.inspect_type_id := old.inspect_type_id;
  new.building_id := old.building_id; new.floor := old.floor; new.unit_id := old.unit_id;
  new.fixed_by := old.fixed_by; new.fixed_at := old.fixed_at;
  new.closed_by := old.closed_by; new.closed_at := old.closed_at;
  new.verified_by := old.verified_by; new.verified_at := old.verified_at;
  new.client_id := old.client_id;
  sn := new.signed_name; sd := new.signed_date;                  -- 簽認人、簽認日期只有「待簽認 → 結案」能寫
  new.signed_name := old.signed_name; new.signed_date := old.signed_date;
  select coalesce(need_sign, false) into sign from public.inspect_types where id = old.inspect_type_id;
  -- 客戶已經簽過名、結過案（重新開案回來的）：複驗合格直接結案，不用再簽。只有簽名圖但沒結成案的不算
  signed := sign and old.signed_date is not null and exists (select 1 from public.defect_photos where defect_id = old.id and kind = 'sign' and deleted_at is null);

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' and new.close_type = '不修' then   -- 提出不修，等複驗確認
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.fixed_date := null; new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after' and deleted_at is null) then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, tw);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'signing' and sign then      -- 複驗確認（修好或同意不修），等客戶簽認
      new.close_type := old.close_type; new.close_reason := old.close_reason; new.verified_by := me; new.verified_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and (not sign or signed) then   -- 複驗確認，結案（簽過的不用再簽）
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.verified_by := me; new.verified_at := now(); new.closed_by := me; new.closed_at := now();
    elsif old.status = 'signing' and new.status = 'closed' then   -- 客戶簽認，結案
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'sign' and deleted_at is null
                     and created_at >= coalesce(old.verified_at, '-infinity')) then   -- 要這一輪複驗後的簽名
        raise exception '請客戶在簽名板簽名';
      end if;
      new.signed_name := sn; new.signed_date := coalesce(sd, tw);
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.closed_by := me; new.closed_at := now();
    elsif old.status in ('fixed','signing') and new.status = 'todo' then     -- 複驗不合格／客戶不認可，退回待修
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.verified_by := null; new.verified_at := null;
      if not signed then new.signed_name := null; new.signed_date := null; end if;
    elsif old.status = 'closed' and new.status = 'todo' and public.is_site_admin(old.site_id) then   -- 總管理者或這個案場的案管理者
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
      new.verified_by := null; new.verified_at := null;
      if not signed then new.signed_name := null; new.signed_date := null; end if;   -- 簽過的保留簽認人
    else
      raise exception '不允許的狀態變更：% → %', old.status, new.status;
    end if;
  else
    new.close_type := old.close_type;
    if old.close_type = '不修' and coalesce(btrim(new.close_reason), '') = '' then
      new.close_reason := old.close_reason;
    end if;
  end if;

  new.updated_at := now(); new.updated_by := me;
  return new;
end $$;

create or replace function public.lock_closed_defect() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return coalesce(new, old); end if;     -- SQL Editor 維護用
  if tg_op = 'DELETE' then
    if old.status = 'closed' then raise exception '已結案的缺失不能刪除'; end if;
    return old;
  end if;
  if old.status <> 'closed' then return new; end if;
  if current_setting('app.list_merge', true) = 'on' then return new; end if;   -- 後台「合併」只改掛清單
  if new.status = 'todo' then
    if not public.is_site_admin(old.site_id) then raise exception '只有管理者可以重新開案'; end if;
    if coalesce(btrim(new.reopen_reason), '') = '' then raise exception '重新開案要填原因'; end if;
    return new;
  end if;
  raise exception '已結案的缺失不能修改，要修改請管理者重新開案';
end $$;

-- ---------- 後台「合併」：全部改掛再刪掉來源，一次完成，中途失敗就都不變 ----------
create or replace function public.merge_list_item(p_table text, p_from bigint, p_to bigint) returns void
language plpgsql security definer set search_path = public as $$
declare a record; b record;
begin
  if p_from = p_to then raise exception '不能合併到自己'; end if;
  if p_table = 'vendors' then
    if not public.is_admin() then raise exception '廠商只有總管理者可以合併'; end if;
    perform 1 from public.vendors where id in (p_from, p_to) for update;
    if (select count(*) from public.vendors where id in (p_from, p_to)) <> 2 then raise exception '找不到要合併的項目，請重新整理'; end if;
  elsif p_table in ('repair_methods', 'spaces', 'items') then
    execute format('select * from public.%I where id = $1 for update', p_table) into a using p_from;
    execute format('select * from public.%I where id = $1 for update', p_table) into b using p_to;
    if a.id is null or b.id is null then raise exception '找不到要合併的項目，請重新整理'; end if;
    if a.site_id <> b.site_id then raise exception '不同案場的項目不能合併'; end if;
    if not public.is_site_admin(a.site_id) then raise exception '只有管理者可以合併'; end if;
    if p_table = 'items' then
      if a.category_id <> b.category_id then raise exception '不同工項的缺失內容不能合併'; end if;
    end if;
  else raise exception '這種清單不能合併'; end if;

  perform set_config('app.list_merge', 'on', true);
  if p_table = 'vendors' then
    update public.defects set fix_vendor_id = case when fix_vendor_id = p_from then p_to else fix_vendor_id end,
                              resp_vendor_id = case when resp_vendor_id = p_from then p_to else resp_vendor_id end
     where fix_vendor_id = p_from or resp_vendor_id = p_from;
    insert into public.category_vendors (site_id, category_id, vendor_id, sort)
      select site_id, category_id, p_to, sort from public.category_vendors where vendor_id = p_from on conflict do nothing;
    delete from public.category_vendors where vendor_id = p_from;
    update public.profiles set vendor_id = p_to where vendor_id = p_from;                     -- 廠商帳號跟著換
    insert into public.user_vendors (user_id, vendor_id) select user_id, p_to from public.user_vendors where vendor_id = p_from on conflict do nothing;
    delete from public.user_vendors where vendor_id = p_from;
    delete from public.vendors where id = p_from;
  elsif p_table = 'repair_methods' then
    update public.defects set repair_method_id = p_to where repair_method_id = p_from;
    delete from public.repair_methods where id = p_from;
  elsif p_table = 'items' then
    update public.defects set item_id = p_to where item_id = p_from;
    delete from public.items where id = p_from;
  else
    update public.defects set space_id = p_to where space_id = p_from;
    delete from public.plan_spaces x where x.space_id = p_from and exists (select 1 from public.plan_spaces y where y.plan_id = x.plan_id and y.space_id = p_to);
    update public.plan_spaces set space_id = p_to where space_id = p_from;
    insert into public.unit_spaces (unit_id, space_id) select unit_id, p_to from public.unit_spaces where space_id = p_from on conflict do nothing;
    delete from public.unit_spaces where space_id = p_from;
    delete from public.spaces where id = p_from;
  end if;
  perform set_config('app.list_merge', 'off', true);
end $$;
revoke all on function public.merge_list_item(text, bigint, bigint) from public, anon;
grant execute on function public.merge_list_item(text, bigint, bigint) to authenticated;

-- ---------- 報告轉檔匯入：斷線重按時接著補照片 ----------
alter table public.report_jobs add column if not exists imported_ids bigint[];   -- 這份報告匯入時建立的缺失編號
create or replace function public.guard_report_job() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); bot boolean; anybot boolean;
begin
  if me is null then return new; end if;                                   -- SQL Editor
  if current_setting('app.report_import', true) = 'on' then return new; end if;   -- 由 import_report_job 標記已匯入
  select coalesce(is_bot, false) into bot from public.profiles where id = me;
  anybot := exists (select 1 from public.profiles where is_bot and active);
  -- 不論誰都不能改：檔案、案場、上傳者
  new.site_id := old.site_id; new.path := old.path; new.file_name := old.file_name;
  new.created_by := old.created_by; new.created_at := old.created_at;
  new.imported_by := old.imported_by; new.imported_at := old.imported_at; new.imported_ids := old.imported_ids;
  if new.status = 'imported' and old.status <> 'imported' then
    raise exception '請在畫面上按「確認匯入」';
  end if;
  if bot or not anybot then                        -- 機器人（或還沒指定機器人的相容模式）
    if bot and new.status is distinct from old.status
       and not (old.status in ('pending','processing') and new.status in ('processing','done','error')) then
      raise exception '轉檔機器人不能把狀態從 % 改成 %', old.status, new.status;
    end if;
    return new;
  end if;
  -- 一般同事：AI 結果、提醒、轉檔時間都不能改
  new.result := old.result; new.processed_at := old.processed_at;
  if new.status is distinct from old.status then
    if old.status = 'error' and new.status = 'pending' then new.message := null;   -- 重新排隊
    else raise exception '轉檔狀態只能由轉檔機器人更新'; end if;
  else
    new.message := old.message;
  end if;
  return new;
end $$;
create or replace function public.import_report_job(p_job bigint, p_rows jsonb) returns bigint[]
language plpgsql security invoker set search_path = public as $$
declare j record; r jsonb; nid bigint; ids bigint[] := '{}';
begin
  if not public.is_staff() then raise exception '只有內部人員可以匯入'; end if;
  select * into j from public.report_jobs where id = p_job for update;
  if not found then raise exception '找不到這份報告'; end if;
  if j.status = 'imported' and j.imported_by = auth.uid() and array_length(j.imported_ids, 1) = jsonb_array_length(p_rows)
     and j.imported_at > now() - interval '1 day' then return j.imported_ids; end if;      -- 上次其實有匯入成功、只是手機沒收到回應：把那次的編號還給他，接著補照片
  if j.status = 'imported' then raise exception '這份報告已經匯入過了'; end if;
  if j.status <> 'done' then raise exception '這份報告還沒轉檔完成'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception '沒有要匯入的缺失'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    insert into public.defects (site_id, inspect_type_id, building_id, floor, unit_id, space_id, category_id, item_id,
                                repair_method_id, fix_vendor_id, resp_vendor_id, description, status, created_by)
    values (j.site_id, (r->>'inspect_type_id')::bigint, (r->>'building_id')::bigint, r->>'floor', (r->>'unit_id')::bigint,
            (r->>'space_id')::bigint, (r->>'category_id')::bigint, (r->>'item_id')::bigint, (r->>'repair_method_id')::bigint,
            (r->>'fix_vendor_id')::bigint, (r->>'resp_vendor_id')::bigint, r->>'description', 'todo', auth.uid())
    returning id into nid;
    ids := ids || nid;
  end loop;
  perform set_config('app.report_import', 'on', true);
  update public.report_jobs set status = 'imported', imported_by = auth.uid(), imported_at = now(), imported_ids = ids where id = p_job;
  perform set_config('app.report_import', 'off', true);
  return ids;
end $$;
revoke all on function public.import_report_job(bigint, jsonb) from public, anon;
grant execute on function public.import_report_job(bigint, jsonb) to authenticated;

commit;
notify pgrst, 'reload schema';
