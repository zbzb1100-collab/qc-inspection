-- 品質查驗系統：資料表、權限、照片儲存空間
-- 全新的資料庫才用這支：貼到 Supabase 左側 SQL Editor，按 Run。
-- 已經在用的資料庫請改跑 db/ 裡編號的增量檔，不要重跑這支：會把「需簽認」「檢查類型／工項屬於哪一區」改回初始值。

-- ========== 使用者 ==========
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null default '',
  email text,
  role text not null default 'user' check (role in ('admin','user')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

alter table public.profiles add column if not exists email text;
update public.profiles p set email = u.email from auth.users u where u.id = p.id and p.email is null;

-- 有人建立帳號時自動建立資料；第一位建立的人自動成為管理者
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name, email, role)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'name', split_part(new.email,'@',1)),
          new.email,
          case when exists (select 1 from public.profiles) then 'user' else 'admin' end)
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'admin' and active)
$$;

create or replace function public.is_active_user() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and active)
$$;

-- ========== 可自行維護的清單 ==========
create table if not exists public.sites (
  id bigint generated always as identity primary key,
  name text not null unique,
  sort int not null default 0,
  active boolean not null default true
);
create table if not exists public.inspect_types (          -- 檢查類型：交屋檢查…
  id bigint generated always as identity primary key,
  name text not null unique,
  sort int not null default 0,
  active boolean not null default true
);
create table if not exists public.buildings (
  id bigint generated always as identity primary key,
  site_id bigint not null references public.sites(id),
  name text not null,
  floors text[] not null default '{}',                      -- 此棟可選的樓層
  sort int not null default 0,
  active boolean not null default true,
  unique (site_id, name)
);
create table if not exists public.units (                  -- 戶別
  id bigint generated always as identity primary key,
  building_id bigint not null references public.buildings(id),
  code text not null,
  sort int not null default 0,
  active boolean not null default true,
  unique (building_id, code)
);
create table if not exists public.plans (                  -- 平面圖：標準層、2F 各一張
  id bigint generated always as identity primary key,
  unit_id bigint not null references public.units(id) on delete cascade,
  variant text not null default '標準層',
  path text not null,                                       -- 存在 plans 儲存空間
  created_at timestamptz not null default now(),
  unique (unit_id, variant)
);
create table if not exists public.spaces (                 -- 空間別
  id bigint generated always as identity primary key,
  inspect_type_id bigint not null references public.inspect_types(id),
  code text not null default '',
  name text not null,
  sort int not null default 0,
  active boolean not null default true,
  unique (inspect_type_id, name)
);
create table if not exists public.plan_spaces (            -- 平面圖上的空間編號位置
  id bigint generated always as identity primary key,
  plan_id bigint not null references public.plans(id) on delete cascade,
  space_id bigint not null references public.spaces(id),
  x numeric not null, y numeric not null,
  unique (plan_id, space_id)
);
create table if not exists public.unit_spaces (           -- 每戶有哪些空間別
  unit_id bigint not null references public.units(id) on delete cascade,
  space_id bigint not null references public.spaces(id) on delete cascade,
  primary key (unit_id, space_id)
);
create table if not exists public.categories (             -- 大分類（工項）
  id bigint generated always as identity primary key,
  name text not null unique,
  sort int not null default 0,
  active boolean not null default true
);
create table if not exists public.items (                  -- 小分類（缺失內容）
  id bigint generated always as identity primary key,
  category_id bigint not null references public.categories(id),
  name text not null,
  sort int not null default 0,
  active boolean not null default true,
  unique (category_id, name)
);
create table if not exists public.vendors (
  id bigint generated always as identity primary key,
  name text not null unique,
  active boolean not null default true
);
create table if not exists public.category_vendors (       -- 工項預設廠商（可多家）
  category_id bigint not null references public.categories(id) on delete cascade,
  vendor_id bigint not null references public.vendors(id) on delete cascade,
  sort int not null default 0,
  primary key (category_id, vendor_id)
);
create table if not exists public.repair_methods (
  id bigint generated always as identity primary key,
  name text not null unique,
  sort int not null default 0,
  active boolean not null default true
);

-- ========== 缺失紀錄 ==========
create table if not exists public.defects (
  id bigint generated always as identity primary key,
  site_id bigint not null references public.sites(id),
  inspect_type_id bigint not null references public.inspect_types(id),
  building_id bigint not null references public.buildings(id),
  floor text not null,
  unit_id bigint not null references public.units(id),
  customer_name text,                                       -- 交屋檢查的客戶名稱
  plan_id bigint references public.plans(id),
  x numeric, y numeric,                                     -- 圖上位置（0~1 的相對比例）
  space_id bigint references public.spaces(id),
  category_id bigint references public.categories(id),
  item_id bigint references public.items(id),
  repair_method_id bigint references public.repair_methods(id),
  fix_vendor_id bigint references public.vendors(id),       -- 修繕廠商
  resp_vendor_id bigint references public.vendors(id),      -- 責任廠商
  planned_date date,
  fixed_date date,
  description text,
  status text not null default 'todo' check (status in ('todo','fixed','closed')),
  close_type text check (close_type in ('複驗合格','不修')),
  close_reason text,
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now(),
  fixed_by uuid references auth.users(id), fixed_at timestamptz,
  closed_by uuid references auth.users(id), closed_at timestamptz
);
create index if not exists defects_unit_idx on public.defects (unit_id, floor);
create index if not exists defects_filter_idx on public.defects (building_id, floor, category_id, status);

create table if not exists public.defect_photos (
  id bigint generated always as identity primary key,
  defect_id bigint not null references public.defects(id) on delete cascade,
  kind text not null check (kind in ('before','after')),   -- 修繕前 / 修繕後
  path text not null,                                       -- 存在 photos 儲存空間
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists defect_photos_idx on public.defect_photos (defect_id);

create or replace function public.touch_defect() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  if new.status = 'fixed' and old.status is distinct from 'fixed' then
    new.fixed_by := auth.uid(); new.fixed_at := now();
  end if;
  if new.status = 'closed' and old.status is distinct from 'closed' then
    new.closed_by := auth.uid(); new.closed_at := now();
  end if;
  return new;
end $$;
drop trigger if exists defects_touch on public.defects;
create trigger defects_touch before update on public.defects
  for each row execute function public.touch_defect();

-- ========== 權限（已關閉自動開放，這裡逐表設定） ==========
revoke all on all tables in schema public from anon;
grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
grant execute on function public.is_admin(), public.is_active_user() to authenticated;

do $$
declare t text;
begin
  -- 清單類：登入者可看，只有管理者可改
  foreach t in array array['sites','inspect_types','buildings','units','plans','spaces','plan_spaces','unit_spaces',
                           'categories','items','vendors','category_vendors','repair_methods'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', t||'_read', t);
    execute format('drop policy if exists %I on public.%I', t||'_write', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.is_active_user())', t||'_read', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.is_admin()) with check (public.is_admin())', t||'_write', t);
  end loop;
end $$;

-- 使用者資料
alter table public.profiles enable row level security;
drop policy if exists profiles_read on public.profiles;
drop policy if exists profiles_admin on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (public.is_active_user());
create policy profiles_admin on public.profiles for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- 缺失：登入者都能看、新增、修改；只有管理者能刪
alter table public.defects enable row level security;
drop policy if exists defects_read on public.defects;
drop policy if exists defects_insert on public.defects;
drop policy if exists defects_update on public.defects;
drop policy if exists defects_delete on public.defects;
create policy defects_read on public.defects for select to authenticated using (public.is_active_user());
create policy defects_insert on public.defects for insert to authenticated
  with check (public.is_active_user() and created_by = auth.uid());
create policy defects_update on public.defects for update to authenticated
  using (public.is_active_user()) with check (public.is_active_user());
create policy defects_delete on public.defects for delete to authenticated using (public.is_admin());

alter table public.defect_photos enable row level security;
drop policy if exists photos_read on public.defect_photos;
drop policy if exists photos_insert on public.defect_photos;
drop policy if exists photos_delete on public.defect_photos;
create policy photos_read on public.defect_photos for select to authenticated using (public.is_active_user());
create policy photos_insert on public.defect_photos for insert to authenticated
  with check (public.is_active_user() and created_by = auth.uid());
create policy photos_delete on public.defect_photos for delete to authenticated
  using (public.is_admin() or created_by = auth.uid());

-- ========== 照片與平面圖儲存空間（私有） ==========
insert into storage.buckets (id, name, public) values ('photos','photos',false), ('plans','plans',false)
  on conflict (id) do nothing;

drop policy if exists storage_photos_read on storage.objects;
drop policy if exists storage_photos_insert on storage.objects;
drop policy if exists storage_photos_delete on storage.objects;
drop policy if exists storage_plans_read on storage.objects;
drop policy if exists storage_plans_write on storage.objects;
create policy storage_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'photos' and public.is_active_user());
create policy storage_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and public.is_active_user());
create policy storage_photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (public.is_admin() or owner = auth.uid()));
create policy storage_plans_read on storage.objects for select to authenticated
  using (bucket_id = 'plans' and public.is_active_user());
create policy storage_plans_write on storage.objects for all to authenticated
  using (bucket_id = 'plans' and public.is_admin()) with check (bucket_id = 'plans' and public.is_admin());

-- ========== 資料保護（同 5_資料保護.sql）==========

-- 1) 缺失：新增一律從「待修」開始；修改時檢查狀態流程，稽核欄位只能由系統填
create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin();
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  -- 不能改的欄位：建立者、建立時間、案場／檢查類型／棟／樓／戶
  new.created_by := old.created_by; new.created_at := old.created_at;
  new.site_id := old.site_id; new.inspect_type_id := old.inspect_type_id;
  new.building_id := old.building_id; new.floor := old.floor; new.unit_id := old.unit_id;
  -- 稽核欄位先沿用舊值，下面依狀態變化由系統填
  new.fixed_by := old.fixed_by; new.fixed_at := old.fixed_at;
  new.closed_by := old.closed_by; new.closed_at := old.closed_at;

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after') then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and new.close_type = '複驗合格' then
      new.close_reason := null; new.closed_by := me; new.closed_at := now();
    elsif old.status in ('todo','fixed') and new.status = 'closed' and new.close_type = '不修' then
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.closed_by := me; new.closed_at := now();
    elsif old.status = 'fixed' and new.status = 'todo' then          -- 複驗不合格，退回待修
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null;
    elsif old.status = 'closed' and new.status = 'todo' and adm then -- 已結案重新開啟：只有管理者
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    else
      raise exception '不允許的狀態變更：% → %', old.status, new.status;
    end if;
  else
    -- 狀態沒變：結案方式不能單獨改（內容、照片、說明大家都能改，最後修改者有紀錄）
    new.close_type := old.close_type;
    if old.status = 'closed' and old.close_type = '不修' and coalesce(btrim(new.close_reason), '') = '' then
      new.close_reason := old.close_reason;
    end if;
  end if;

  new.updated_at := now(); new.updated_by := me;
  return new;
end $$;

drop trigger if exists defects_touch on public.defects;
drop trigger if exists defects_guard on public.defects;
create trigger defects_guard before insert or update on public.defects
  for each row execute function public.guard_defect();

-- 2) 照片：只能放進「已存在的缺失編號」資料夾（路徑＝缺失編號/檔名），不能隨意上傳
drop policy if exists storage_photos_insert on storage.objects;
create policy storage_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and public.is_active_user()
              and exists (select 1 from public.defects d where d.id::text = (storage.foldername(name))[1]));

-- 3) 照片紀錄：只能掛在存在的缺失上，且路徑要在該缺失的資料夾內
drop policy if exists photos_insert on public.defect_photos;
create policy photos_insert on public.defect_photos for insert to authenticated
  with check (public.is_active_user() and created_by = auth.uid() and path like defect_id::text || '/%');

-- ========== 廠商帳號（同 6_廠商帳號.sql）==========

alter table public.profiles add column if not exists vendor_id bigint references public.vendors(id);
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in ('admin','user','vendor'));

-- 內部人員（管理者＋一般）
create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and active and role in ('admin','user'))
$$;
-- 目前登入的廠商帳號對應哪一家廠商（不是廠商帳號就是 null）
create or replace function public.my_vendor() returns bigint
language sql stable security definer set search_path = public as $$
  select vendor_id from public.profiles where id = auth.uid() and active and role = 'vendor'
$$;
create or replace function public.can_see_defect(did bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_staff() or exists (select 1 from public.defects d where d.id = did and d.fix_vendor_id = public.my_vendor())
$$;
grant execute on function public.is_staff(), public.my_vendor(), public.can_see_defect(bigint) to authenticated;

-- 帳號資料：內部人員看得到全部；廠商只看得到自己
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated
  using (public.is_staff() or id = auth.uid());

-- 缺失
drop policy if exists defects_read on public.defects;
drop policy if exists defects_insert on public.defects;
drop policy if exists defects_update on public.defects;
create policy defects_read on public.defects for select to authenticated
  using (public.is_staff() or fix_vendor_id = public.my_vendor());
create policy defects_insert on public.defects for insert to authenticated
  with check (public.is_staff() and created_by = auth.uid());
create policy defects_update on public.defects for update to authenticated
  using (public.is_staff() or fix_vendor_id = public.my_vendor())
  with check (public.is_staff() or fix_vendor_id = public.my_vendor());

-- 照片紀錄：廠商只能加「修繕後」照片到自己的缺失
drop policy if exists photos_read on public.defect_photos;
drop policy if exists photos_insert on public.defect_photos;
create policy photos_read on public.defect_photos for select to authenticated
  using (public.can_see_defect(defect_id));
create policy photos_insert on public.defect_photos for insert to authenticated
  with check (public.is_active_user() and created_by = auth.uid() and path like defect_id::text || '/%'
              and (public.is_staff() or (kind = 'after' and public.can_see_defect(defect_id))));

-- 照片檔案：廠商只讀寫自己缺失的資料夾
drop policy if exists storage_photos_read on storage.objects;
drop policy if exists storage_photos_insert on storage.objects;
create policy storage_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'photos' and (public.is_staff() or exists (select 1 from public.defects d
         where d.id::text = (storage.foldername(name))[1] and d.fix_vendor_id = public.my_vendor())));
create policy storage_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and public.is_active_user() and exists (select 1 from public.defects d
         where d.id::text = (storage.foldername(name))[1] and (public.is_staff() or d.fix_vendor_id = public.my_vendor())));

-- 缺失觸發器：廠商只能改「修繕完成日」並把待修改成已修繕，其他欄位一律保持原樣
create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin(); vend bigint := public.my_vendor();
        fd date; st text;
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    if vend is not null then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if vend is not null then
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

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after') then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and new.close_type = '複驗合格' then
      new.close_reason := null; new.closed_by := me; new.closed_at := now();
    elsif old.status in ('todo','fixed') and new.status = 'closed' and new.close_type = '不修' then
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.closed_by := me; new.closed_at := now();
    elsif old.status = 'fixed' and new.status = 'todo' then
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null;
    elsif old.status = 'closed' and new.status = 'todo' and adm then
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    else
      raise exception '不允許的狀態變更：% → %', old.status, new.status;
    end if;
  else
    new.close_type := old.close_type;
    if old.status = 'closed' and old.close_type = '不修' and coalesce(btrim(new.close_reason), '') = '' then
      new.close_reason := old.close_reason;
    end if;
  end if;

  new.updated_at := now(); new.updated_by := me;
  return new;
end $$;

-- ========== 待簽認（同 7_待簽認.sql）==========

alter table public.inspect_types add column if not exists need_sign boolean not null default false;
update public.inspect_types set need_sign = true where name in ('驗交屋','已交屋報修','第三方驗收','公設第三方驗收') and need_sign = false;

alter table public.defects drop constraint if exists defects_status_check;
alter table public.defects add constraint defects_status_check check (status in ('todo','fixed','signing','closed'));
alter table public.defects add column if not exists verified_by uuid references auth.users(id);
alter table public.defects add column if not exists verified_at timestamptz;
alter table public.defects add column if not exists signed_name text;     -- 簽認人
alter table public.defects add column if not exists signed_date date;     -- 簽認日期
-- 以前已結案（複驗合格）的，把複驗人補成結案人
update public.defects set verified_by = closed_by, verified_at = closed_at
  where status = 'closed' and close_type = '複驗合格' and verified_at is null;

create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin(); vend bigint := public.my_vendor();
        fd date; st text; sign boolean;
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    if vend is not null then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if vend is not null then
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
  select coalesce(need_sign, false) into sign from public.inspect_types where id = old.inspect_type_id;

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after') then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'signing' and sign then      -- 複驗合格，等客戶簽認
      new.close_type := null; new.close_reason := null; new.verified_by := me; new.verified_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and new.close_type = '複驗合格' and not sign then
      new.close_reason := null; new.verified_by := me; new.verified_at := now(); new.closed_by := me; new.closed_at := now();
    elsif old.status = 'signing' and new.status = 'closed' and new.close_type = '複驗合格' then   -- 客戶簽認，結案
      if coalesce(btrim(new.signed_name), '') = '' then raise exception '請填簽認人'; end if;
      new.signed_date := coalesce(new.signed_date, current_date);
      new.close_reason := null; new.closed_by := me; new.closed_at := now();
    elsif old.status in ('todo','fixed','signing') and new.status = 'closed' and new.close_type = '不修' then
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.closed_by := me; new.closed_at := now();
    elsif old.status in ('fixed','signing') and new.status = 'todo' then     -- 複驗不合格／客戶不認可，退回待修
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.verified_by := null; new.verified_at := null;
      new.signed_name := null; new.signed_date := null;
    elsif old.status = 'closed' and new.status = 'todo' and adm then
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
      new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    else
      raise exception '不允許的狀態變更：% → %', old.status, new.status;
    end if;
  else
    new.close_type := old.close_type;
    if old.status = 'closed' and old.close_type = '不修' and coalesce(btrim(new.close_reason), '') = '' then
      new.close_reason := old.close_reason;
    end if;
  end if;

  new.updated_at := now(); new.updated_by := me;
  return new;
end $$;

-- ========== 簽名板（同 8_簽名板.sql）==========

alter table public.defect_photos drop constraint if exists defect_photos_kind_check;
alter table public.defect_photos add constraint defect_photos_kind_check check (kind in ('before','after','sign'));

create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin(); vend bigint := public.my_vendor();
        fd date; st text; sign boolean;
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    if vend is not null then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if vend is not null then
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
  select coalesce(need_sign, false) into sign from public.inspect_types where id = old.inspect_type_id;

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after') then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'signing' and sign then      -- 複驗合格，等客戶簽認
      new.close_type := null; new.close_reason := null; new.verified_by := me; new.verified_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and new.close_type = '複驗合格' and not sign then
      new.close_reason := null; new.verified_by := me; new.verified_at := now(); new.closed_by := me; new.closed_at := now();
    elsif old.status = 'signing' and new.status = 'closed' and new.close_type = '複驗合格' then   -- 客戶簽認，結案
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'sign'
                     and created_at >= coalesce(old.verified_at, '-infinity')) then   -- 要這一輪複驗後的簽名
        raise exception '請客戶在簽名板簽名';
      end if;
      new.signed_date := coalesce(new.signed_date, current_date);
      new.close_reason := null; new.closed_by := me; new.closed_at := now();
    elsif old.status in ('todo','fixed','signing') and new.status = 'closed' and new.close_type = '不修' then
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.closed_by := me; new.closed_at := now();
    elsif old.status in ('fixed','signing') and new.status = 'todo' then     -- 複驗不合格／客戶不認可，退回待修
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.verified_by := null; new.verified_at := null;
      new.signed_name := null; new.signed_date := null;
    elsif old.status = 'closed' and new.status = 'todo' and adm then
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
      new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    else
      raise exception '不允許的狀態變更：% → %', old.status, new.status;
    end if;
  else
    new.close_type := old.close_type;
    if old.status = 'closed' and old.close_type = '不修' and coalesce(btrim(new.close_reason), '') = '' then
      new.close_reason := old.close_reason;
    end if;
  end if;

  new.updated_at := now(); new.updated_by := me;
  return new;
end $$;

-- ========== 不修複驗（同 9_不修複驗.sql）==========
create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin(); vend bigint := public.my_vendor();
        fd date; st text; sign boolean;
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    if vend is not null then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if vend is not null then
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
  select coalesce(need_sign, false) into sign from public.inspect_types where id = old.inspect_type_id;

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' and new.close_type = '不修' then   -- 提出不修，等複驗確認
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.fixed_date := null; new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after') then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'signing' and sign then      -- 複驗確認（修好或同意不修），等客戶簽認
      new.close_type := old.close_type; new.close_reason := old.close_reason; new.verified_by := me; new.verified_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and not sign then   -- 複驗確認，結案
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.verified_by := me; new.verified_at := now(); new.closed_by := me; new.closed_at := now();
    elsif old.status = 'signing' and new.status = 'closed' then   -- 客戶簽認，結案
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'sign'
                     and created_at >= coalesce(old.verified_at, '-infinity')) then   -- 要這一輪複驗後的簽名
        raise exception '請客戶在簽名板簽名';
      end if;
      new.signed_date := coalesce(new.signed_date, current_date);
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.closed_by := me; new.closed_at := now();
    elsif old.status in ('fixed','signing') and new.status = 'todo' then     -- 複驗不合格／客戶不認可，退回待修
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.verified_by := null; new.verified_at := null;
      new.signed_name := null; new.signed_date := null;
    elsif old.status = 'closed' and new.status = 'todo' and adm then
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
      new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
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

-- 10_報告轉檔：同事在系統上傳驗屋報告 PDF → 排程的 AI 讀完把結果寫回 → 同事在系統預覽、補選、匯入
-- 需先執行過 6_廠商帳號.sql（用到 is_staff）。貼到 Supabase SQL Editor 按 Run，可重複執行。

create table if not exists public.report_jobs (
  id bigint generated always as identity primary key,
  site_id bigint not null references public.sites(id),
  file_name text not null,                  -- 原始檔名
  path text not null,                       -- reports 儲存空間裡的路徑：<id>/report.pdf
  vendor text,                              -- 驗屋公司（選填，例：鷹眼）
  building_id bigint references public.buildings(id),
  floor text,
  unit_id bigint references public.units(id),
  inspect_type_id bigint references public.inspect_types(id),
  note text,                                -- 上傳者給 AI 的補充說明
  status text not null default 'pending' check (status in ('pending','processing','done','error','imported')),
  result jsonb,                             -- {"rows":[{棟別,樓層,…,照片}], "skip":[[編號,內容,原因]]}
  message text,                             -- 轉檔失敗原因或 AI 給的提醒
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  processed_at timestamptz,
  imported_by uuid references auth.users(id),
  imported_at timestamptz,
  updated_at timestamptz not null default now()
);
create index if not exists report_jobs_status_idx on public.report_jobs (status, created_at);

grant select, insert, update, delete on public.report_jobs to authenticated;
alter table public.report_jobs enable row level security;
drop policy if exists report_jobs_read on public.report_jobs;
drop policy if exists report_jobs_insert on public.report_jobs;
drop policy if exists report_jobs_update on public.report_jobs;
drop policy if exists report_jobs_delete on public.report_jobs;
create policy report_jobs_read on public.report_jobs for select to authenticated using (public.is_staff());
create policy report_jobs_insert on public.report_jobs for insert to authenticated with check (public.is_staff() and created_by = auth.uid());
create policy report_jobs_update on public.report_jobs for update to authenticated using (public.is_staff()) with check (public.is_staff());
create policy report_jobs_delete on public.report_jobs for delete to authenticated using (public.is_admin() or created_by = auth.uid());

create or replace function public.touch_report_job() returns trigger
language plpgsql as $$ begin new.updated_at := now(); return new; end $$;
drop trigger if exists report_jobs_touch on public.report_jobs;
create trigger report_jobs_touch before update on public.report_jobs for each row execute function public.touch_report_job();

-- 報告與裁好的照片放在私有的 reports 儲存空間（<job id>/report.pdf、<job id>/photos/xxx.jpg）
insert into storage.buckets (id, name, public) values ('reports','reports',false) on conflict (id) do nothing;
drop policy if exists storage_reports_read on storage.objects;
drop policy if exists storage_reports_insert on storage.objects;
drop policy if exists storage_reports_update on storage.objects;
drop policy if exists storage_reports_delete on storage.objects;
create policy storage_reports_read on storage.objects for select to authenticated using (bucket_id = 'reports' and public.is_staff());
create policy storage_reports_insert on storage.objects for insert to authenticated with check (bucket_id = 'reports' and public.is_staff());
create policy storage_reports_update on storage.objects for update to authenticated using (bucket_id = 'reports' and public.is_staff());
create policy storage_reports_delete on storage.objects for delete to authenticated using (bucket_id = 'reports' and (public.is_admin() or owner = auth.uid()));

-- 11_立即轉檔：管理員在「報告」分頁勾選待轉檔的報告按「立即轉檔」→ 那幾份排到最前面，並馬上叫排程跑一次
-- 需先執行過 10_報告轉檔.sql。貼到 Supabase SQL Editor 按 Run，可重複執行。
-- 另外要在 Supabase 部署 fire-convert 小程式（supabase/functions/fire-convert/index.ts），步驟見 docs/立即轉檔設定.md。

alter table public.report_jobs add column if not exists urgent boolean not null default false;   -- 管理員要求立即轉檔
alter table public.report_jobs add column if not exists urgent_by uuid references auth.users(id);
alter table public.report_jobs add column if not exists urgent_at timestamptz;
create index if not exists report_jobs_urgent_idx on public.report_jobs (status, urgent desc, created_at);

-- 只有管理員能把報告標成立即轉檔；一般使用者照樣只能上傳排隊
create or replace function public.touch_report_job() returns trigger
language plpgsql as $$
begin
  if new.urgent and not coalesce(old.urgent, false) then
    if not public.is_admin() then raise exception '只有管理員可以要求立即轉檔'; end if;
    new.urgent_by := auth.uid(); new.urgent_at := now();
  end if;
  new.updated_at := now(); return new;
end $$;

create or replace function public.guard_report_job_insert() returns trigger
language plpgsql as $$
begin
  if new.urgent and not public.is_admin() then new.urgent := false; end if;
  if new.urgent then new.urgent_by := auth.uid(); new.urgent_at := now(); end if;
  return new;
end $$;
drop trigger if exists report_jobs_guard_insert on public.report_jobs;
create trigger report_jobs_guard_insert before insert on public.report_jobs for each row execute function public.guard_report_job_insert();

-- ========== 12 專有戶／公設 ==========

create table if not exists public.zones (                  -- 第 1 層：專有戶、公設
  id bigint generated always as identity primary key,
  name text not null unique,
  unit_label text not null default '戶別',                  -- 第 5 層叫什麼：戶別／使用空間
  sort int not null default 0,
  active boolean not null default true
);
insert into public.zones(name, unit_label, sort) values ('專有戶', '戶別', 1), ('公設', '使用空間', 2) on conflict (name) do nothing;

alter table public.buildings add column if not exists zone_id bigint references public.zones(id);       -- 這棟屬於哪一區
alter table public.inspect_types add column if not exists zone_ids bigint[] not null default '{}';     -- 空的＝每區都出現
alter table public.categories add column if not exists zone_ids bigint[] not null default '{}';
alter table public.units add column if not exists floors text[] not null default '{}';                 -- 空的＝這棟每層都有

-- 現有資料歸到專有戶（只動還沒設定的）
update public.buildings set zone_id = (select id from public.zones where name = '專有戶') where zone_id is null;
update public.inspect_types set zone_ids = array[(select id from public.zones where name = '專有戶')] where zone_ids = '{}';
update public.categories set zone_ids = array[(select id from public.zones where name = '專有戶')] where zone_ids = '{}';

grant select, insert, update, delete on public.zones to authenticated;
alter table public.zones enable row level security;
drop policy if exists zones_read on public.zones;
drop policy if exists zones_write on public.zones;
create policy zones_read on public.zones for select to authenticated using (public.is_active_user());
create policy zones_write on public.zones for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ========== 13 棟別多區 ==========
alter table public.buildings add column if not exists zone_ids bigint[] not null default '{}';   -- 這棟出現在哪幾區
update public.buildings set zone_ids = array[zone_id] where zone_ids = '{}' and zone_id is not null;
alter table public.units add column if not exists zone_id bigint references public.zones(id);   -- 這戶／使用空間屬於哪一區
update public.units u set zone_id = b.zone_id from public.buildings b where u.building_id = b.id and u.zone_id is null;

-- ========== 14 分區樓層 ==========
alter table public.buildings add column if not exists zone_floors jsonb not null default '{}';   -- {"區分id": ["2F","3F",…]}，沒設定的區用 floors

-- ========== 15 一棟一區 ==========

-- 沒執行過 13、14 也可以直接跑
alter table public.buildings add column if not exists zone_ids bigint[] not null default '{}';
alter table public.buildings add column if not exists zone_floors jsonb not null default '{}';
alter table public.units add column if not exists zone_id bigint references public.zones(id);

alter table public.buildings drop constraint if exists buildings_site_id_name_key;
alter table public.buildings drop constraint if exists buildings_site_zone_name_key;
alter table public.buildings add constraint buildings_site_zone_name_key unique (site_id, zone_id, name);

do $$
declare b record; z bigint; nb bigint; zf text[];
begin
  for b in select * from public.buildings where coalesce(array_length(zone_ids, 1), 0) > 1 loop
    foreach z in array b.zone_ids loop
      continue when z = b.zone_id;
      select coalesce(array_agg(x), b.floors) into zf from jsonb_array_elements_text(coalesce(b.zone_floors -> z::text, '[]'::jsonb)) x;
      insert into public.buildings(site_id, name, floors, sort, active, zone_id, zone_ids)
        values (b.site_id, b.name, zf, b.sort, b.active, z, array[z])
        on conflict (site_id, zone_id, name) do nothing;
      select id into nb from public.buildings where site_id = b.site_id and zone_id = z and name = b.name;
      update public.defects d set building_id = nb from public.units u where d.unit_id = u.id and u.building_id = b.id and u.zone_id = z;
      update public.report_jobs j set building_id = nb from public.units u where j.unit_id = u.id and u.building_id = b.id and u.zone_id = z;
      update public.units set building_id = nb where building_id = b.id and zone_id = z;
    end loop;
    select coalesce(array_agg(x), b.floors) into zf from jsonb_array_elements_text(coalesce(b.zone_floors -> b.zone_id::text, '[]'::jsonb)) x;
    update public.buildings set zone_ids = array[zone_id], floors = zf, zone_floors = '{}' where id = b.id;
  end loop;
end $$;

-- 戶別跟著所屬的棟（同一棟的戶別都同一區）
update public.units u set zone_id = b.zone_id from public.buildings b where u.building_id = b.id and u.zone_id is distinct from b.zone_id;

-- ========== 16 空間別分區 ==========
alter table public.spaces add column if not exists zone_ids bigint[] not null default '{}';   -- 空的＝每區都出現
update public.spaces s set zone_ids = z.ids
from (
  select us.space_id, array_agg(distinct coalesce(b.zone_id, (select id from public.zones order by sort, id limit 1))) as ids
  from public.unit_spaces us join public.units u on u.id = us.unit_id join public.buildings b on b.id = u.building_id
  group by us.space_id
) z
where s.id = z.space_id and s.zone_ids = '{}' and array_length(z.ids, 1) = 1;

-- 17_缺失內容分區：同一個工項，專有戶和公設底下可以有不同的缺失內容
-- 現有缺失內容先維持「兩區都出現」（空的＝每區都有），到後台「工項與缺失」切到專有戶或公設，把不用的那一區取消勾選即可。
-- 需先執行過 12_專有公設.sql。貼到 Supabase SQL Editor 按 Run，可重複執行。
alter table public.items add column if not exists zone_ids bigint[] not null default '{}';   -- 空的＝每區都出現

-- 18_缺失內容各區一份：同一個工項底下，專有戶和公設各有自己的一份缺失內容，新增、改名、刪除互不影響
-- 現在兩區共用的缺失內容會複製成兩份；已經有的缺失紀錄，依戶別屬於哪一區，接到那一區的那份。
-- 需先執行過 12_專有公設.sql。貼到 Supabase SQL Editor 按 Run，可重複執行。
alter table public.items add column if not exists zone_ids bigint[] not null default '{}';
alter table public.items add column if not exists zone_id bigint references public.zones(id);   -- 這一條屬於哪一區
alter table public.items drop constraint if exists items_category_id_name_key;                  -- 同一工項兩區可以有同名的缺失內容

do $$
declare r record; z bigint; keep bigint; nid bigint; z0 bigint;
begin
  select id into z0 from public.zones order by sort, id limit 1;
  for r in select * from public.items where zone_id is null order by id loop
    keep := null;
    for z in select id from public.zones where r.zone_ids = '{}' or id = any(r.zone_ids) order by sort, id loop
      if keep is null then
        keep := z; update public.items set zone_id = z, zone_ids = array[z] where id = r.id;
      else
        insert into public.items (category_id, name, sort, active, zone_id, zone_ids)
          values (r.category_id, r.name, r.sort, r.active, z, array[z]) returning id into nid;
        -- 這一區戶別的舊紀錄改接到這一區的那份
        update public.defects d set item_id = nid
          from public.units u join public.buildings b on b.id = u.building_id
          where d.unit_id = u.id and d.item_id = r.id and coalesce(b.zone_id, z0) = z;
      end if;
    end loop;
  end loop;
end $$;

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'items_category_zone_name_key') then
    alter table public.items add constraint items_category_zone_name_key unique (category_id, zone_id, name);
  end if;
end $$;
-- 19_申請帳號.sql：同事在登入頁自己申請帳號，管理者開通後才能用
-- 新建立的帳號一律先「停用」並標記「待開通」（第一位帳號仍自動成為管理者）。
-- 這支可以重複執行，不會動到已經存在的帳號。
alter table public.profiles add column if not exists pending boolean not null default false;

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare first boolean := not exists (select 1 from public.profiles);
begin
  insert into public.profiles (id, name, email, role, active, pending)
  values (new.id,
          coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''), split_part(new.email,'@',1)),
          new.email,
          case when first then 'admin' else 'user' end,
          first, not first)
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ========== 20_異動紀錄與結案鎖定 ==========
-- 20_異動紀錄與結案鎖定.sql
-- 每次新增、修改、刪除缺失，以及新增、刪除照片，都自動記一筆：誰、什麼時候、哪些欄位從什麼改成什麼。
-- 紀錄只能看、不能改也不能刪（沒有開放寫入權限，只有資料庫觸發器會寫）。缺失刪掉後紀錄仍保留。
-- 可重複執行。

create table if not exists public.defect_logs (
  id bigint generated always as identity primary key,
  defect_id bigint not null,                 -- 不設外鍵：缺失刪除後紀錄仍保留
  action text not null,                      -- 新增／修改／刪除／新增照片／刪除照片
  changes jsonb not null default '{}'::jsonb, -- 修改：{欄位: [舊值, 新值]}；新增／刪除：整筆內容
  by_user uuid default auth.uid(),
  at timestamptz not null default now()
);
create index if not exists defect_logs_defect_idx on public.defect_logs (defect_id, at);

grant select on public.defect_logs to authenticated;
alter table public.defect_logs enable row level security;
drop policy if exists defect_logs_read on public.defect_logs;
create policy defect_logs_read on public.defect_logs for select to authenticated
  using (public.is_staff() or public.can_see_defect(defect_id));
-- 不建立 insert／update／delete 權限：網頁端無法寫入或竄改

create or replace function public.log_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb; n jsonb; diff jsonb := '{}'::jsonb; k text;
  skip text[] := array['updated_at','updated_by','created_at','fixed_at','closed_at','verified_at'];
begin
  if tg_op = 'INSERT' then
    insert into public.defect_logs (defect_id, action, changes) values (new.id, '新增', to_jsonb(new) - skip);
    return new;
  elsif tg_op = 'DELETE' then
    insert into public.defect_logs (defect_id, action, changes) values (old.id, '刪除', to_jsonb(old));
    return old;
  end if;
  o := to_jsonb(old); n := to_jsonb(new);
  for k in select jsonb_object_keys(n) loop
    if not (k = any(skip)) and (o -> k) is distinct from (n -> k) then
      diff := diff || jsonb_build_object(k, jsonb_build_array(o -> k, n -> k));
    end if;
  end loop;
  if diff <> '{}'::jsonb then
    insert into public.defect_logs (defect_id, action, changes) values (new.id, '修改', diff);
  end if;
  return new;
end $$;
drop trigger if exists defects_log on public.defects;
create trigger defects_log after insert or update or delete on public.defects
  for each row execute function public.log_defect();

create or replace function public.log_defect_photo() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.defect_logs (defect_id, action, changes)
    values (new.defect_id, '新增照片', jsonb_build_object('kind', new.kind, 'path', new.path));
    return new;
  end if;
  -- 整筆缺失被刪除時照片會連帶刪除，那時已有「刪除」紀錄，不再逐張記
  if exists (select 1 from public.defects where id = old.defect_id) then
    insert into public.defect_logs (defect_id, action, changes)
    values (old.defect_id, '刪除照片', jsonb_build_object('kind', old.kind, 'path', old.path));
  end if;
  return old;
end $$;
drop trigger if exists defect_photos_log on public.defect_photos;
create trigger defect_photos_log after insert or delete on public.defect_photos
  for each row execute function public.log_defect_photo();

-- ===== 結案鎖定（2026-10-23 LMS：照改善報告） =====
-- 已結案的缺失誰都不能改、不能刪、不能加刪照片；要修改只能由管理者「重新開案」並填原因。
-- 重新開案只把狀態退回待修，舊的結案資料都留在上面的異動紀錄裡。
alter table public.defects add column if not exists reopen_reason text;

create or replace function public.lock_closed_defect() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return coalesce(new, old); end if;     -- SQL Editor 維護用
  if tg_op = 'DELETE' then
    if old.status = 'closed' then raise exception '已結案的缺失不能刪除'; end if;
    return old;
  end if;
  if old.status <> 'closed' then return new; end if;
  if new.status = 'todo' then
    if not public.is_admin() then raise exception '只有管理者可以重新開案'; end if;
    if coalesce(btrim(new.reopen_reason), '') = '' then raise exception '重新開案要填原因'; end if;
    return new;
  end if;
  raise exception '已結案的缺失不能修改，要修改請管理者重新開案';
end $$;
-- 名稱排在 defects_guard 前面，先檢查
drop trigger if exists defects_closed_lock on public.defects;
create trigger defects_closed_lock before update or delete on public.defects
  for each row execute function public.lock_closed_defect();

create or replace function public.lock_closed_photo() returns trigger
language plpgsql security definer set search_path = public as $$
declare did bigint := coalesce(new.defect_id, old.defect_id);
begin
  if auth.uid() is null then return coalesce(new, old); end if;
  if exists (select 1 from public.defects where id = did and status = 'closed') then
    raise exception '已結案的缺失不能新增或刪除照片';
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists defect_photos_closed_lock on public.defect_photos;
create trigger defect_photos_closed_lock before insert or delete on public.defect_photos
  for each row execute function public.lock_closed_photo();

-- ========== 21_照片保護 ==========
-- 21_照片保護.sql
-- 照片刪除改成「軟刪除」：只標記已刪除、檔案保留，管理者可以在缺失表單還原。
-- 不能刪的照片：已結案缺失的照片（20 已擋）、客戶簽名、已修繕／待簽認時最後一張修繕後照片。
-- 真正刪除照片紀錄只能在 SQL Editor 由管理者做。需先執行 20_異動紀錄與結案鎖定.sql。可重複執行。

alter table public.defect_photos add column if not exists deleted_at timestamptz;
alter table public.defect_photos add column if not exists deleted_by uuid references auth.users(id);

drop policy if exists photos_update on public.defect_photos;
create policy photos_update on public.defect_photos for update to authenticated
  using (public.is_admin() or created_by = auth.uid())
  with check (public.is_admin() or created_by = auth.uid());
drop policy if exists photos_delete on public.defect_photos;
create policy photos_delete on public.defect_photos for delete to authenticated using (false);
drop policy if exists storage_photos_delete on storage.objects;
create policy storage_photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (public.is_admin() or owner = auth.uid()) and not exists (
    select 1 from public.defect_photos p where p.path = storage.objects.name));   -- 只能清掉沒有紀錄的檔案（上傳失敗或整筆缺失已刪）

create or replace function public.guard_photo() returns trigger
language plpgsql security definer set search_path = public as $$
declare d record;
begin
  if auth.uid() is null then return new; end if;
  -- 只能改「刪除／還原」，其他欄位保持原樣
  new.defect_id := old.defect_id; new.kind := old.kind; new.path := old.path;
  new.created_by := old.created_by; new.created_at := old.created_at;
  if new.deleted_at is not distinct from old.deleted_at then return new; end if;
  select * into d from public.defects where id = old.defect_id;
  if d.status = 'closed' then raise exception '已結案的缺失不能刪除或還原照片'; end if;
  if new.deleted_at is null then                       -- 還原
    if not public.is_admin() then raise exception '只有管理者可以還原照片'; end if;
    new.deleted_by := null; return new;
  end if;
  if old.kind = 'sign' then raise exception '客戶簽名不能刪除'; end if;
  if old.kind = 'after' and d.status in ('fixed','signing') and d.close_type is distinct from '不修'
     and not exists (select 1 from public.defect_photos where defect_id = old.defect_id and kind = 'after'
                     and deleted_at is null and id <> old.id) then
    raise exception '已修繕的缺失至少要留一張修繕後照片';
  end if;
  new.deleted_at := now(); new.deleted_by := auth.uid();
  return new;
end $$;
drop trigger if exists defect_photos_guard on public.defect_photos;
create trigger defect_photos_guard before update on public.defect_photos
  for each row execute function public.guard_photo();

-- 異動紀錄也記照片刪除／還原
create or replace function public.log_photo_soft() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.deleted_at is distinct from old.deleted_at then
    insert into public.defect_logs (defect_id, action, changes)
    values (new.defect_id, case when new.deleted_at is null then '還原照片' else '刪除照片' end,
            jsonb_build_object('kind', new.kind, 'path', new.path));
  end if;
  return new;
end $$;
drop trigger if exists defect_photos_log_soft on public.defect_photos;
create trigger defect_photos_log_soft after update on public.defect_photos
  for each row execute function public.log_photo_soft();

-- 狀態檢查改成只算沒被刪除的照片（其餘規則同 9_不修複驗.sql）
create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin(); vend bigint := public.my_vendor();
        fd date; st text; sign boolean;
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    if vend is not null then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if vend is not null then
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
  select coalesce(need_sign, false) into sign from public.inspect_types where id = old.inspect_type_id;

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' and new.close_type = '不修' then   -- 提出不修，等複驗確認
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.fixed_date := null; new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after' and deleted_at is null) then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'signing' and sign then      -- 複驗確認（修好或同意不修），等客戶簽認
      new.close_type := old.close_type; new.close_reason := old.close_reason; new.verified_by := me; new.verified_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and not sign then   -- 複驗確認，結案
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.verified_by := me; new.verified_at := now(); new.closed_by := me; new.closed_at := now();
    elsif old.status = 'signing' and new.status = 'closed' then   -- 客戶簽認，結案
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'sign' and deleted_at is null
                     and created_at >= coalesce(old.verified_at, '-infinity')) then   -- 要這一輪複驗後的簽名
        raise exception '請客戶在簽名板簽名';
      end if;
      new.signed_date := coalesce(new.signed_date, current_date);
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.closed_by := me; new.closed_at := now();
    elsif old.status in ('fixed','signing') and new.status = 'todo' then     -- 複驗不合格／客戶不認可，退回待修
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.verified_by := null; new.verified_at := null;
      new.signed_name := null; new.signed_date := null;
    elsif old.status = 'closed' and new.status = 'todo' and adm then
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
      new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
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

-- ========== 22_匯入紀錄與轉檔權限 ==========
-- 22_匯入紀錄與轉檔權限.sql
-- 1. 設定 Excel 匯入批次紀錄：誰、什麼時候、哪個檔、是否完整同步、各表新增／修改／刪除／停用了哪些。
-- 2. 報告轉檔權限分離：AI 轉檔結果只有「轉檔機器人」帳號能寫；同事只能重新排隊、要求立即轉檔、確認匯入。
-- 3. 確認匯入改成一次完成：缺失全部寫入後才標記「已匯入」，中途失敗就一筆都不寫，也不會被兩個人重複匯入。
-- 執行後請把轉檔機器人帳號標記起來（Email 換成機器人用的那個）：
--   update public.profiles set is_bot = true where email = '機器人的 Email';
-- 還沒標記機器人之前，轉檔照舊可以跑（相容模式）。可重複執行。

-- ---------- 1. 設定匯入紀錄 ----------
create table if not exists public.settings_import_logs (
  id bigint generated always as identity primary key,
  site_id bigint references public.sites(id),
  file_name text,
  full_sync boolean not null default false,
  summary jsonb not null default '[]'::jsonb,
  by_user uuid default auth.uid() references auth.users(id),
  at timestamptz not null default now()
);
grant select, insert on public.settings_import_logs to authenticated;
alter table public.settings_import_logs enable row level security;
drop policy if exists settings_import_logs_read on public.settings_import_logs;
drop policy if exists settings_import_logs_insert on public.settings_import_logs;
create policy settings_import_logs_read on public.settings_import_logs for select to authenticated using (public.is_admin());
create policy settings_import_logs_insert on public.settings_import_logs for insert to authenticated
  with check (public.is_admin() and by_user = auth.uid());
-- 不開放修改、刪除

-- ---------- 2. 轉檔機器人 ----------
alter table public.profiles add column if not exists is_bot boolean not null default false;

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
  new.imported_by := old.imported_by; new.imported_at := old.imported_at;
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
drop trigger if exists report_jobs_guard on public.report_jobs;
create trigger report_jobs_guard before update on public.report_jobs
  for each row execute function public.guard_report_job();

-- ---------- 3. 確認匯入（一次完成） ----------
-- p_rows：[{inspect_type_id, building_id, floor, unit_id, space_id, category_id, item_id, repair_method_id,
--           fix_vendor_id, resp_vendor_id, description}, …]；回傳新缺失的編號（同順序），照片由網頁接著上傳。
create or replace function public.import_report_job(p_job bigint, p_rows jsonb) returns bigint[]
language plpgsql security invoker set search_path = public as $$
declare j record; r jsonb; nid bigint; ids bigint[] := '{}';
begin
  if not public.is_staff() then raise exception '只有內部人員可以匯入'; end if;
  select * into j from public.report_jobs where id = p_job for update;
  if not found then raise exception '找不到這份報告'; end if;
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
  update public.report_jobs set status = 'imported', imported_by = auth.uid(), imported_at = now() where id = p_job;
  perform set_config('app.report_import', 'off', true);
  return ids;
end $$;
grant execute on function public.import_report_job(bigint, jsonb) to authenticated;

-- ========== 23_案場權限 ==========
-- 23_案場權限.sql
-- 每個帳號只看得到被開通的案場：案場、棟別、戶別、平面圖、缺失、照片、異動紀錄、報告轉檔、照片與平面圖檔案都照這個規則。
-- 管理者看得到全部案場。清單（檢查類型、工項、缺失內容、空間別、廠商、修繕方式）仍是各案場共用。
-- 執行時會把「現有的每個帳號」開通到「現有的每個案場」，所以跑完不會有人突然看不到資料。
-- 之後在後台「帳號」逐人勾選可用案場。需先執行 20、21、22。可重複執行。

create table if not exists public.user_sites (
  user_id uuid not null references public.profiles(id) on delete cascade,
  site_id bigint not null references public.sites(id) on delete cascade,
  granted_by uuid default auth.uid(),
  granted_at timestamptz not null default now(),
  primary key (user_id, site_id)
);
-- 第一次執行：現有帳號 × 現有案場全部開通（之後重跑不會把管理者取消的再加回來）
do $$ begin
  if not exists (select 1 from public.user_sites) then
    insert into public.user_sites (user_id, site_id) select p.id, s.id from public.profiles p cross join public.sites s;
  end if;
end $$;

grant select, insert, delete on public.user_sites to authenticated;
alter table public.user_sites enable row level security;
drop policy if exists user_sites_read on public.user_sites;
drop policy if exists user_sites_write on public.user_sites;
create policy user_sites_read on public.user_sites for select to authenticated using (user_id = auth.uid() or public.is_admin());
create policy user_sites_write on public.user_sites for all to authenticated using (public.is_admin()) with check (public.is_admin());

create or replace function public.has_site(sid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or (public.is_active_user() and exists (
    select 1 from public.user_sites where user_id = auth.uid() and site_id = sid))
$$;
create or replace function public.can_see_defect(did bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.defects d where d.id = did and public.has_site(d.site_id)
                 and (public.is_staff() or d.fix_vendor_id = public.my_vendor()))
$$;
grant execute on function public.has_site(bigint), public.can_see_defect(bigint) to authenticated;

-- 案場與現場結構
drop policy if exists sites_read on public.sites;
create policy sites_read on public.sites for select to authenticated using (public.has_site(id));
drop policy if exists buildings_read on public.buildings;
create policy buildings_read on public.buildings for select to authenticated using (public.has_site(site_id));
drop policy if exists units_read on public.units;
create policy units_read on public.units for select to authenticated
  using (exists (select 1 from public.buildings b where b.id = building_id and public.has_site(b.site_id)));
drop policy if exists unit_spaces_read on public.unit_spaces;
create policy unit_spaces_read on public.unit_spaces for select to authenticated
  using (exists (select 1 from public.units u join public.buildings b on b.id = u.building_id where u.id = unit_id and public.has_site(b.site_id)));
drop policy if exists plans_read on public.plans;
create policy plans_read on public.plans for select to authenticated
  using (exists (select 1 from public.units u join public.buildings b on b.id = u.building_id where u.id = unit_id and public.has_site(b.site_id)));
drop policy if exists plan_spaces_read on public.plan_spaces;
create policy plan_spaces_read on public.plan_spaces for select to authenticated
  using (exists (select 1 from public.plans p join public.units u on u.id = p.unit_id join public.buildings b on b.id = u.building_id
                 where p.id = plan_id and public.has_site(b.site_id)));

-- 缺失、照片、異動紀錄
drop policy if exists defects_read on public.defects;
drop policy if exists defects_insert on public.defects;
drop policy if exists defects_update on public.defects;
create policy defects_read on public.defects for select to authenticated
  using (public.has_site(site_id) and (public.is_staff() or fix_vendor_id = public.my_vendor()));
create policy defects_insert on public.defects for insert to authenticated
  with check (public.is_staff() and public.has_site(site_id) and created_by = auth.uid());
create policy defects_update on public.defects for update to authenticated
  using (public.has_site(site_id) and (public.is_staff() or fix_vendor_id = public.my_vendor()))
  with check (public.has_site(site_id) and (public.is_staff() or fix_vendor_id = public.my_vendor()));
-- photos_read 已經是 can_see_defect，跟著上面的新定義
drop policy if exists defect_logs_read on public.defect_logs;
create policy defect_logs_read on public.defect_logs for select to authenticated
  using (public.can_see_defect(defect_id) or public.is_admin());   -- 已刪除缺失的紀錄只有管理者看得到

-- 報告轉檔
drop policy if exists report_jobs_read on public.report_jobs;
drop policy if exists report_jobs_insert on public.report_jobs;
drop policy if exists report_jobs_update on public.report_jobs;
create policy report_jobs_read on public.report_jobs for select to authenticated using (public.is_staff() and public.has_site(site_id));
create policy report_jobs_insert on public.report_jobs for insert to authenticated
  with check (public.is_staff() and public.has_site(site_id) and created_by = auth.uid());
create policy report_jobs_update on public.report_jobs for update to authenticated
  using (public.is_staff() and public.has_site(site_id)) with check (public.is_staff() and public.has_site(site_id));

-- 檔案：照片、平面圖、報告都要能對到使用者看得到的那筆資料
drop policy if exists storage_photos_read on storage.objects;
create policy storage_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'photos' and exists (select 1 from public.defects d
         where d.id::text = (storage.foldername(name))[1] and public.can_see_defect(d.id)));
drop policy if exists storage_plans_read on storage.objects;
create policy storage_plans_read on storage.objects for select to authenticated
  using (bucket_id = 'plans' and (public.is_admin() or exists (select 1 from public.plans p
         join public.units u on u.id = p.unit_id join public.buildings b on b.id = u.building_id
         where p.path = storage.objects.name and public.has_site(b.site_id))));
drop policy if exists storage_reports_read on storage.objects;
create policy storage_reports_read on storage.objects for select to authenticated
  using (bucket_id = 'reports' and public.is_staff() and exists (select 1 from public.report_jobs j
         where split_part(j.path, '/', 1) = (storage.foldername(name))[1] and public.has_site(j.site_id)));

-- ========== 24_簽認紀錄 ==========
-- 24_簽認紀錄.sql
-- 每次客戶簽名（單筆或整戶）都留一筆簽認紀錄：當時涵蓋哪些缺失、每筆的內容、簽認人、日期、簽名圖。
-- 之後這戶有新增或重新開案的缺失，填寫頁會提示「需要重新簽認」。紀錄只能新增、不能改或刪。
-- 需先執行 23_案場權限.sql。可重複執行。

create table if not exists public.sign_records (
  id bigint generated always as identity primary key,
  site_id bigint not null references public.sites(id),
  inspect_type_id bigint references public.inspect_types(id),
  unit_id bigint references public.units(id),
  floor text,
  defect_ids bigint[] not null default '{}',
  snapshot jsonb not null default '[]'::jsonb,     -- [{id, 編號, 空間, 工項, 缺失內容, 說明, 結案方式}]
  signed_name text,
  signed_date date,
  sign_path text,                                   -- 簽名圖（photos 儲存空間）
  by_user uuid default auth.uid() references auth.users(id),
  at timestamptz not null default now()
);
create index if not exists sign_records_unit_idx on public.sign_records (unit_id, inspect_type_id, at desc);

grant select, insert on public.sign_records to authenticated;
alter table public.sign_records enable row level security;
drop policy if exists sign_records_read on public.sign_records;
drop policy if exists sign_records_insert on public.sign_records;
create policy sign_records_read on public.sign_records for select to authenticated
  using (public.is_staff() and public.has_site(site_id));
create policy sign_records_insert on public.sign_records for insert to authenticated
  with check (public.is_staff() and public.has_site(site_id) and by_user = auth.uid());

-- ========== 25_重新開案免重簽 ==========
-- 25_重新開案免重簽.sql
-- 需簽認的檢查類型：客戶已經簽過名的缺失（重新開案回來的），複驗合格就直接結案，不用再請客戶簽一次；
-- 原本的簽認人、簽認日期保留。還沒簽過的照舊 複驗合格 → 待簽認 → 客戶簽名結案。
-- 需先執行 21。可重複執行。

create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin(); vend bigint := public.my_vendor();
        fd date; st text; sign boolean; signed boolean;
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    if vend is not null then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if vend is not null then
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
  select coalesce(need_sign, false) into sign from public.inspect_types where id = old.inspect_type_id;
  -- 客戶已經簽過名（重新開案回來的）：複驗合格直接結案，不用再簽
  signed := sign and exists (select 1 from public.defect_photos where defect_id = old.id and kind = 'sign' and deleted_at is null);

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' and new.close_type = '不修' then   -- 提出不修，等複驗確認
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.fixed_date := null; new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after' and deleted_at is null) then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'signing' and sign then      -- 複驗確認（修好或同意不修），等客戶簽認
      new.close_type := old.close_type; new.close_reason := old.close_reason; new.verified_by := me; new.verified_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and (not sign or signed) then   -- 複驗確認，結案（簽過的不用再簽）
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.verified_by := me; new.verified_at := now(); new.closed_by := me; new.closed_at := now();
      if signed then new.signed_name := old.signed_name; new.signed_date := old.signed_date; end if;
    elsif old.status = 'signing' and new.status = 'closed' then   -- 客戶簽認，結案
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'sign' and deleted_at is null
                     and created_at >= coalesce(old.verified_at, '-infinity')) then   -- 要這一輪複驗後的簽名
        raise exception '請客戶在簽名板簽名';
      end if;
      new.signed_date := coalesce(new.signed_date, current_date);
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.closed_by := me; new.closed_at := now();
    elsif old.status in ('fixed','signing') and new.status = 'todo' then     -- 複驗不合格／客戶不認可，退回待修
      new.close_type := null; new.close_reason := null; new.fixed_date := null;
      new.fixed_by := null; new.fixed_at := null; new.verified_by := null; new.verified_at := null;
      if not signed then new.signed_name := null; new.signed_date := null; end if;
    elsif old.status = 'closed' and new.status = 'todo' and adm then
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

-- ========== 26_廠商帳號多家公司 ==========
-- 26_廠商帳號多家公司.sql
-- 同一批人用不同公司名接案：一個廠商帳號除了主要的公司，還可以加「其他公司名」，
-- 登入後看得到修繕廠商是這幾家公司的缺失（仍只限勾選的可用案場）。報表、扣款照樣分公司名。
-- 需先執行 23。可重複執行。

create table if not exists public.user_vendors (
  user_id uuid not null references public.profiles(id) on delete cascade,
  vendor_id bigint not null references public.vendors(id) on delete cascade,
  primary key (user_id, vendor_id)
);
grant select, insert, delete on public.user_vendors to authenticated;
alter table public.user_vendors enable row level security;
drop policy if exists user_vendors_read on public.user_vendors;
drop policy if exists user_vendors_write on public.user_vendors;
create policy user_vendors_read on public.user_vendors for select to authenticated using (user_id = auth.uid() or public.is_staff());
create policy user_vendors_write on public.user_vendors for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- 這家公司是不是目前登入的廠商帳號的（主要公司或其他公司名）
create or replace function public.is_my_vendor(vid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select vid is not null and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active and p.role = 'vendor'
    and (p.vendor_id = vid or exists (select 1 from public.user_vendors uv where uv.user_id = p.id and uv.vendor_id = vid)))
$$;
create or replace function public.can_see_defect(did bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.defects d where d.id = did and public.has_site(d.site_id)
                 and (public.is_staff() or public.is_my_vendor(d.fix_vendor_id)))
$$;
grant execute on function public.is_my_vendor(bigint), public.can_see_defect(bigint) to authenticated;

drop policy if exists defects_read on public.defects;
drop policy if exists defects_update on public.defects;
create policy defects_read on public.defects for select to authenticated
  using (public.has_site(site_id) and (public.is_staff() or public.is_my_vendor(fix_vendor_id)));
create policy defects_update on public.defects for update to authenticated
  using (public.has_site(site_id) and (public.is_staff() or public.is_my_vendor(fix_vendor_id)))
  with check (public.has_site(site_id) and (public.is_staff() or public.is_my_vendor(fix_vendor_id)));

drop policy if exists storage_photos_insert on storage.objects;
create policy storage_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and public.is_active_user() and exists (select 1 from public.defects d
         where d.id::text = (storage.foldername(name))[1] and (public.is_staff() or public.is_my_vendor(d.fix_vendor_id))));

-- ========== 27_清單各案場一份與案管理者 ==========
-- 27_清單各案場一份與案管理者.sql
-- 1. 檢查類型、空間別、工項、缺失內容、工項預設廠商、修繕方式改成「各案場一份」，改了只影響那個案場。
--    第一次執行時：現有清單歸給缺失最多的案場（武東二段）；其他已建的案場各複製一份，那些案場原本的缺失、戶別空間、平面圖空間標記會改指到自己那份。
--    廠商名單仍是全公司共用。
-- 2. 管理者分兩種：
--    總管理者（帳號角色「管理者」）：所有案場都能管，開案場、改廠商名稱／合併、指定案管理者。
--    案管理者（帳號頁在某個案場勾「案管理者」）：只能改那個案場的後台、重新開案、還原照片；可以開通申請帳號、把人加進或移出自己的案場。
-- 需先執行 20~26。執行前請先備份（Database → Backups）。可重複執行。

-- ---------- 案管理者 ----------
alter table public.user_sites add column if not exists is_admin boolean not null default false;
grant update on public.user_sites to authenticated;

create or replace function public.is_site_admin(sid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or exists (select 1 from public.user_sites us join public.profiles p on p.id = us.user_id
    where us.user_id = auth.uid() and us.site_id = sid and us.is_admin and p.active and p.role = 'user')
$$;
create or replace function public.is_any_site_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or exists (select 1 from public.user_sites us join public.profiles p on p.id = us.user_id
    where us.user_id = auth.uid() and us.is_admin and p.active and p.role = 'user')
$$;
create or replace function public.unit_site(uid bigint) returns bigint
language sql stable security definer set search_path = public as $$
  select b.site_id from public.units u join public.buildings b on b.id = u.building_id where u.id = uid
$$;
-- 案管理者能管的帳號：不是總管理者、不是自己，而且這個人目前的案場全都是我當案管理者的（或還沒有任何案場，例如待開通）
create or replace function public.can_manage_user(uid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or (uid <> auth.uid() and public.is_any_site_admin()
    and exists (select 1 from public.profiles where id = uid and role <> 'admin')
    and not exists (select 1 from public.user_sites us where us.user_id = uid and not public.is_site_admin(us.site_id)))
$$;
grant execute on function public.is_site_admin(bigint), public.is_any_site_admin(), public.unit_site(bigint), public.can_manage_user(uuid) to authenticated;

-- ---------- 清單加上案場 ----------
alter table public.inspect_types add column if not exists site_id bigint references public.sites(id) on delete cascade;
alter table public.categories add column if not exists site_id bigint references public.sites(id) on delete cascade;
alter table public.repair_methods add column if not exists site_id bigint references public.sites(id) on delete cascade;
alter table public.spaces add column if not exists site_id bigint references public.sites(id) on delete cascade;
alter table public.items add column if not exists site_id bigint references public.sites(id) on delete cascade;
alter table public.category_vendors add column if not exists site_id bigint references public.sites(id) on delete cascade;
-- 名稱改成同一案場內不能重複（不同案場可以同名）
alter table public.inspect_types drop constraint if exists inspect_types_name_key;
alter table public.categories drop constraint if exists categories_name_key;
alter table public.repair_methods drop constraint if exists repair_methods_name_key;

-- 把 src 案場的清單複製一份給 dst 案場，並把 dst 案場的缺失、戶別空間、平面圖空間標記改指到新的那份
create or replace function public.copy_site_lists(src bigint, dst bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  create temp table if not exists _m (t text, old_id bigint, new_id bigint) on commit drop;
  delete from _m;
  insert into public.inspect_types (site_id, name, sort, active, need_sign, zone_ids)
    select dst, name, sort, active, need_sign, zone_ids from public.inspect_types where site_id = src;
  insert into _m select 't', a.id, b.id from public.inspect_types a join public.inspect_types b on b.site_id = dst and b.name = a.name where a.site_id = src;
  insert into public.categories (site_id, name, sort, active, zone_ids)
    select dst, name, sort, active, zone_ids from public.categories where site_id = src;
  insert into _m select 'c', a.id, b.id from public.categories a join public.categories b on b.site_id = dst and b.name = a.name where a.site_id = src;
  insert into public.repair_methods (site_id, name, sort, active)
    select dst, name, sort, active from public.repair_methods where site_id = src;
  insert into _m select 'r', a.id, b.id from public.repair_methods a join public.repair_methods b on b.site_id = dst and b.name = a.name where a.site_id = src;
  insert into public.spaces (site_id, inspect_type_id, code, name, sort, active, zone_ids)
    select dst, m.new_id, s.code, s.name, s.sort, s.active, s.zone_ids from public.spaces s join _m m on m.t = 't' and m.old_id = s.inspect_type_id where s.site_id = src;
  insert into _m select 's', a.id, b.id from public.spaces a join _m m on m.t = 't' and m.old_id = a.inspect_type_id
    join public.spaces b on b.site_id = dst and b.inspect_type_id = m.new_id and b.name = a.name where a.site_id = src;
  insert into public.items (site_id, category_id, name, sort, active, zone_ids, zone_id)
    select dst, m.new_id, i.name, i.sort, i.active, i.zone_ids, i.zone_id from public.items i join _m m on m.t = 'c' and m.old_id = i.category_id where i.site_id = src;
  insert into _m select 'i', a.id, b.id from public.items a join _m m on m.t = 'c' and m.old_id = a.category_id
    join public.items b on b.site_id = dst and b.category_id = m.new_id and b.name = a.name and b.zone_id is not distinct from a.zone_id where a.site_id = src;
  insert into public.category_vendors (site_id, category_id, vendor_id, sort)
    select dst, m.new_id, cv.vendor_id, cv.sort from public.category_vendors cv join _m m on m.t = 'c' and m.old_id = cv.category_id where cv.site_id = src;
  -- dst 案場原本指到共用清單的資料，改指到自己那份
  update public.defects d set
    inspect_type_id = coalesce((select new_id from _m where t = 't' and old_id = d.inspect_type_id), d.inspect_type_id),
    category_id = coalesce((select new_id from _m where t = 'c' and old_id = d.category_id), d.category_id),
    repair_method_id = coalesce((select new_id from _m where t = 'r' and old_id = d.repair_method_id), d.repair_method_id),
    space_id = coalesce((select new_id from _m where t = 's' and old_id = d.space_id), d.space_id),
    item_id = coalesce((select new_id from _m where t = 'i' and old_id = d.item_id), d.item_id)
  where d.site_id = dst;
  update public.report_jobs j set inspect_type_id = coalesce((select new_id from _m where t = 't' and old_id = j.inspect_type_id), j.inspect_type_id)
  where j.site_id = dst;
  insert into public.unit_spaces (unit_id, space_id)
    select us.unit_id, m.new_id from public.unit_spaces us join _m m on m.t = 's' and m.old_id = us.space_id
    where public.unit_site(us.unit_id) = dst on conflict do nothing;
  delete from public.unit_spaces us using _m m where m.t = 's' and m.old_id = us.space_id and public.unit_site(us.unit_id) = dst;
  update public.plan_spaces ps set space_id = m.new_id from _m m, public.plans p
    where m.t = 's' and m.old_id = ps.space_id and p.id = ps.plan_id and public.unit_site(p.unit_id) = dst;
end $$;
revoke all on function public.copy_site_lists(bigint, bigint) from public, authenticated;

-- 第一次執行：現有清單歸給缺失最多的案場，其他案場各複製一份（搬資料時暫停缺失的檢查與異動紀錄）
do $$
declare h bigint; st record;
begin
  if not exists (select 1 from public.inspect_types where site_id is null)
     and not exists (select 1 from public.categories where site_id is null)
     and not exists (select 1 from public.repair_methods where site_id is null) then return; end if;
  select id into h from public.sites order by (select count(*) from public.defects d where d.site_id = sites.id) desc, sort, id limit 1;
  if h is null then return; end if;
  update public.inspect_types set site_id = h where site_id is null;
  update public.categories set site_id = h where site_id is null;
  update public.repair_methods set site_id = h where site_id is null;
  update public.spaces s set site_id = t.site_id from public.inspect_types t where t.id = s.inspect_type_id and s.site_id is null;
  update public.items i set site_id = c.site_id from public.categories c where c.id = i.category_id and i.site_id is null;
  update public.category_vendors cv set site_id = c.site_id from public.categories c where c.id = cv.category_id and cv.site_id is null;
  alter table public.defects disable trigger user;
  for st in select id from public.sites where id <> h loop
    perform public.copy_site_lists(h, st.id);
  end loop;
  alter table public.defects enable trigger user;
end $$;

alter table public.inspect_types alter column site_id set not null;
alter table public.categories alter column site_id set not null;
alter table public.repair_methods alter column site_id set not null;
alter table public.spaces alter column site_id set not null;
alter table public.items alter column site_id set not null;
alter table public.category_vendors alter column site_id set not null;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'inspect_types_site_name_key') then
    alter table public.inspect_types add constraint inspect_types_site_name_key unique (site_id, name); end if;
  if not exists (select 1 from pg_constraint where conname = 'categories_site_name_key') then
    alter table public.categories add constraint categories_site_name_key unique (site_id, name); end if;
  if not exists (select 1 from pg_constraint where conname = 'repair_methods_site_name_key') then
    alter table public.repair_methods add constraint repair_methods_site_name_key unique (site_id, name); end if;
end $$;

-- 缺失內容、工項預設廠商跟著工項的案場；空間別沒給案場就跟著檢查類型
create or replace function public.list_site_follow() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name in ('items', 'category_vendors') then
    select site_id into new.site_id from public.categories where id = new.category_id;
  elsif tg_table_name = 'spaces' and new.site_id is null then
    select site_id into new.site_id from public.inspect_types where id = new.inspect_type_id;
  end if;
  return new;
end $$;
drop trigger if exists items_site on public.items;
create trigger items_site before insert or update on public.items for each row execute function public.list_site_follow();
drop trigger if exists category_vendors_site on public.category_vendors;
create trigger category_vendors_site before insert or update on public.category_vendors for each row execute function public.list_site_follow();
drop trigger if exists spaces_site on public.spaces;
create trigger spaces_site before insert or update on public.spaces for each row execute function public.list_site_follow();

-- 缺失選的檢查類型、空間、工項、缺失內容、修繕方式都要是這個案場的
create or replace function public.check_defect_site() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return new; end if;
  if (new.inspect_type_id is not null and not exists (select 1 from public.inspect_types where id = new.inspect_type_id and site_id = new.site_id))
     or (new.space_id is not null and not exists (select 1 from public.spaces where id = new.space_id and site_id = new.site_id))
     or (new.category_id is not null and not exists (select 1 from public.categories where id = new.category_id and site_id = new.site_id))
     or (new.item_id is not null and not exists (select 1 from public.items where id = new.item_id and site_id = new.site_id))
     or (new.repair_method_id is not null and not exists (select 1 from public.repair_methods where id = new.repair_method_id and site_id = new.site_id)) then
    raise exception '選的項目不屬於這個案場，請重新整理頁面再選一次';
  end if;
  return new;
end $$;
drop trigger if exists defects_site_check on public.defects;
create trigger defects_site_check before insert or update on public.defects for each row execute function public.check_defect_site();

-- ---------- 清單與現場結構的權限 ----------
do $$
declare t text;
begin
  foreach t in array array['inspect_types','categories','repair_methods','spaces','items','category_vendors','buildings'] loop
    execute format('drop policy if exists %I on public.%I', t||'_read', t);
    execute format('drop policy if exists %I on public.%I', t||'_write', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.has_site(site_id))', t||'_read', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.is_site_admin(site_id)) with check (public.is_site_admin(site_id))', t||'_write', t);
  end loop;
end $$;
drop policy if exists units_write on public.units;
create policy units_write on public.units for all to authenticated
  using (public.is_site_admin((select site_id from public.buildings where id = building_id)))
  with check (public.is_site_admin((select site_id from public.buildings where id = building_id)));
drop policy if exists unit_spaces_write on public.unit_spaces;
create policy unit_spaces_write on public.unit_spaces for all to authenticated
  using (public.is_site_admin(public.unit_site(unit_id))) with check (public.is_site_admin(public.unit_site(unit_id)));
drop policy if exists plans_write on public.plans;
create policy plans_write on public.plans for all to authenticated
  using (public.is_site_admin(public.unit_site(unit_id))) with check (public.is_site_admin(public.unit_site(unit_id)));
drop policy if exists plan_spaces_write on public.plan_spaces;
create policy plan_spaces_write on public.plan_spaces for all to authenticated
  using (public.is_site_admin((select public.unit_site(unit_id) from public.plans where id = plan_id)))
  with check (public.is_site_admin((select public.unit_site(unit_id) from public.plans where id = plan_id)));
-- 平面圖檔名開頭是 u<戶別編號>-
drop policy if exists storage_plans_write on storage.objects;
create policy storage_plans_write on storage.objects for all to authenticated
  using (bucket_id = 'plans' and (public.is_admin() or public.is_site_admin(public.unit_site(nullif(substring(name from '^u([0-9]+)-'), '')::bigint))))
  with check (bucket_id = 'plans' and (public.is_admin() or public.is_site_admin(public.unit_site(nullif(substring(name from '^u([0-9]+)-'), '')::bigint))));
-- 廠商：全公司共用；案管理者可以新增，改名、合併、刪除只有總管理者
drop policy if exists vendors_write on public.vendors;
drop policy if exists vendors_insert on public.vendors;
drop policy if exists vendors_change on public.vendors;
create policy vendors_insert on public.vendors for insert to authenticated with check (public.is_any_site_admin());
create policy vendors_change on public.vendors for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ---------- 缺失、照片：管理動作改成「這個案場的管理者」 ----------
drop policy if exists defects_delete on public.defects;
create policy defects_delete on public.defects for delete to authenticated using (public.is_site_admin(site_id));
drop policy if exists photos_update on public.defect_photos;
create policy photos_update on public.defect_photos for update to authenticated
  using (created_by = auth.uid() or public.is_site_admin((select site_id from public.defects where id = defect_id)))
  with check (created_by = auth.uid() or public.is_site_admin((select site_id from public.defects where id = defect_id)));
drop policy if exists storage_photos_delete on storage.objects;
create policy storage_photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (public.is_any_site_admin() or owner = auth.uid()) and not exists (
    select 1 from public.defect_photos p where p.path = storage.objects.name));

create or replace function public.lock_closed_defect() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return coalesce(new, old); end if;     -- SQL Editor 維護用
  if tg_op = 'DELETE' then
    if old.status = 'closed' then raise exception '已結案的缺失不能刪除'; end if;
    return old;
  end if;
  if old.status <> 'closed' then return new; end if;
  if new.status = 'todo' then
    if not public.is_site_admin(old.site_id) then raise exception '只有管理者可以重新開案'; end if;
    if coalesce(btrim(new.reopen_reason), '') = '' then raise exception '重新開案要填原因'; end if;
    return new;
  end if;
  raise exception '已結案的缺失不能修改，要修改請管理者重新開案';
end $$;

create or replace function public.guard_photo() returns trigger
language plpgsql security definer set search_path = public as $$
declare d record;
begin
  if auth.uid() is null then return new; end if;
  -- 只能改「刪除／還原」，其他欄位保持原樣
  new.defect_id := old.defect_id; new.kind := old.kind; new.path := old.path;
  new.created_by := old.created_by; new.created_at := old.created_at;
  if new.deleted_at is not distinct from old.deleted_at then return new; end if;
  select * into d from public.defects where id = old.defect_id;
  if d.status = 'closed' then raise exception '已結案的缺失不能刪除或還原照片'; end if;
  if new.deleted_at is null then                       -- 還原
    if not public.is_site_admin(d.site_id) then raise exception '只有管理者可以還原照片'; end if;
    new.deleted_by := null; return new;
  end if;
  if old.kind = 'sign' then raise exception '客戶簽名不能刪除'; end if;
  if old.kind = 'after' and d.status in ('fixed','signing') and d.close_type is distinct from '不修'
     and not exists (select 1 from public.defect_photos where defect_id = old.defect_id and kind = 'after'
                     and deleted_at is null and id <> old.id) then
    raise exception '已修繕的缺失至少要留一張修繕後照片';
  end if;
  new.deleted_at := now(); new.deleted_by := auth.uid();
  return new;
end $$;

-- 狀態檢查：重新開案改成這個案場的管理者（其餘同 25）
create or replace function public.guard_defect() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); adm boolean := public.is_admin(); vend bigint := public.my_vendor();
        fd date; st text; sign boolean; signed boolean;
begin
  if me is null then return new; end if;   -- 在 SQL Editor 由管理者直接執行時不檢查

  if tg_op = 'INSERT' then
    if vend is not null then raise exception '廠商帳號不能新增缺失'; end if;
    new.status := 'todo'; new.close_type := null; new.close_reason := null; new.fixed_date := null;
    new.fixed_by := null; new.fixed_at := null; new.closed_by := null; new.closed_at := null;
    new.verified_by := null; new.verified_at := null; new.signed_name := null; new.signed_date := null;
    new.created_by := me; new.created_at := now(); new.updated_by := null; new.updated_at := now();
    return new;
  end if;

  if vend is not null then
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
  select coalesce(need_sign, false) into sign from public.inspect_types where id = old.inspect_type_id;
  -- 客戶已經簽過名（重新開案回來的）：複驗合格直接結案，不用再簽
  signed := sign and exists (select 1 from public.defect_photos where defect_id = old.id and kind = 'sign' and deleted_at is null);

  if new.status is distinct from old.status then
    if old.status = 'todo' and new.status = 'fixed' and new.close_type = '不修' then   -- 提出不修，等複驗確認
      if coalesce(btrim(new.close_reason), '') = '' then raise exception '不修要填原因'; end if;
      new.fixed_date := null; new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'todo' and new.status = 'fixed' then
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'after' and deleted_at is null) then
        raise exception '要先上傳修繕後照片，才能標示修繕完成';
      end if;
      new.close_type := null; new.close_reason := null;
      new.fixed_date := coalesce(new.fixed_date, current_date);
      new.fixed_by := me; new.fixed_at := now();
    elsif old.status = 'fixed' and new.status = 'signing' and sign then      -- 複驗確認（修好或同意不修），等客戶簽認
      new.close_type := old.close_type; new.close_reason := old.close_reason; new.verified_by := me; new.verified_at := now();
    elsif old.status = 'fixed' and new.status = 'closed' and (not sign or signed) then   -- 複驗確認，結案（簽過的不用再簽）
      new.close_type := coalesce(old.close_type, '複驗合格'); new.close_reason := old.close_reason;
      new.verified_by := me; new.verified_at := now(); new.closed_by := me; new.closed_at := now();
      if signed then new.signed_name := old.signed_name; new.signed_date := old.signed_date; end if;
    elsif old.status = 'signing' and new.status = 'closed' then   -- 客戶簽認，結案
      if not exists (select 1 from public.defect_photos where defect_id = new.id and kind = 'sign' and deleted_at is null
                     and created_at >= coalesce(old.verified_at, '-infinity')) then   -- 要這一輪複驗後的簽名
        raise exception '請客戶在簽名板簽名';
      end if;
      new.signed_date := coalesce(new.signed_date, current_date);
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

-- ---------- 帳號 ----------
-- 案管理者看得到自己案場的人員名單；開通、加入／移出自己的案場；只有總管理者能指定案管理者
drop policy if exists user_sites_read on public.user_sites;
drop policy if exists user_sites_write on public.user_sites;
drop policy if exists user_sites_insert on public.user_sites;
drop policy if exists user_sites_delete on public.user_sites;
drop policy if exists user_sites_update on public.user_sites;
create policy user_sites_read on public.user_sites for select to authenticated
  using (user_id = auth.uid() or public.is_site_admin(site_id));
create policy user_sites_insert on public.user_sites for insert to authenticated
  with check (public.is_admin() or (public.is_site_admin(site_id) and not is_admin
    and exists (select 1 from public.profiles where id = user_id and role <> 'admin')));
create policy user_sites_delete on public.user_sites for delete to authenticated
  using (public.is_admin() or (public.is_site_admin(site_id) and not is_admin and user_id <> auth.uid()));
create policy user_sites_update on public.user_sites for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists profiles_site_admin on public.profiles;
create policy profiles_site_admin on public.profiles for update to authenticated
  using (public.can_manage_user(id)) with check (public.can_manage_user(id));
-- 案管理者不能把人設成管理者，也不能改 Email、轉檔機器人標記
create or replace function public.guard_profile() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.is_admin() then return new; end if;
  if new.role = 'admin' then raise exception '只有總管理者可以把人設成管理者'; end if;
  new.id := old.id; new.email := old.email; new.is_bot := old.is_bot;
  return new;
end $$;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before update on public.profiles for each row execute function public.guard_profile();

drop policy if exists user_vendors_write on public.user_vendors;
create policy user_vendors_write on public.user_vendors for all to authenticated
  using (public.can_manage_user(user_id)) with check (public.can_manage_user(user_id));

-- 設定匯入紀錄：各案場的管理者看自己案場的
drop policy if exists settings_import_logs_read on public.settings_import_logs;
drop policy if exists settings_import_logs_insert on public.settings_import_logs;
create policy settings_import_logs_read on public.settings_import_logs for select to authenticated using (public.is_site_admin(site_id));
create policy settings_import_logs_insert on public.settings_import_logs for insert to authenticated
  with check (public.is_site_admin(site_id) and by_user = auth.uid());

-- ========== 28_速度與防呆 ==========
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
