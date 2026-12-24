\set QUIET on
\pset tuples_only on
\set ON_ERROR_STOP 1
-- 帳號：1 總管理者、2 案管理者(案場1)、3 一般(案場1、2)、5 一般(只有案場2)、6 廠商乙(案場1)
insert into auth.users(id,email) values ('00000000-0000-0000-0000-000000000005','u2@x'),('00000000-0000-0000-0000-000000000006','v@x');
update public.profiles set active=true, pending=false where email in ('u2@x','v@x');
update public.profiles set role='vendor', vendor_id=2 where email='v@x';
insert into public.user_sites(user_id,site_id) values ('00000000-0000-0000-0000-000000000005',2),('00000000-0000-0000-0000-000000000006',1);
update public.user_sites set is_admin=true where user_id='00000000-0000-0000-0000-000000000002' and site_id=1;
insert into public.buildings(site_id,name,floors) values (1,'B棟','{2F}'); insert into public.units(building_id,code) select id,'B1' from public.buildings where name='B棟';

create function pg_temp.as_u(n int) returns void language sql as $$ select set_config('test.uid','00000000-0000-0000-0000-00000000000'||n,false) $$;
create function pg_temp.t(label text, q text, want text) returns void language plpgsql as $$   -- want：'ok' 或預期的錯誤訊息片段、或 'rows=N'
declare n int; got text;
begin
  begin execute q; get diagnostics n = row_count; got := 'rows='||n;
  exception when others then got := sqlerrm; end;
  if (want='ok' and got ~ '^rows=[1-9]') or (want<>'ok' and position(want in got)>0) then raise notice 'ok %', label; else raise notice 'BAD % → 得到「%」，應該是「%」', label, got, want; end if;
end $$;
create function pg_temp.ins(ov jsonb) returns text language sql as $$   -- 組一筆案場 1 的合法缺失，再蓋掉幾個欄位
  select format('insert into public.defects(%s) values (%s)', string_agg(quote_ident(key), ','), string_agg(coalesce(quote_literal(value),'null'), ','))
  from jsonb_each_text('{"site_id":1,"inspect_type_id":2,"building_id":1,"floor":"8F","unit_id":1,"space_id":1,"category_id":1,"item_id":1,"fix_vendor_id":2,"created_by":"00000000-0000-0000-0000-000000000003"}'::jsonb || ov) $$;
grant usage on schema public to authenticated;
set role authenticated;

select pg_temp.as_u(3);
select pg_temp.t('正常新增', pg_temp.ins('{"client_id":"11111111-1111-1111-1111-111111111111"}'), 'ok');
select pg_temp.t('重送同一筆被擋', pg_temp.ins('{"client_id":"11111111-1111-1111-1111-111111111111"}'), 'defects_client_id_key');
select pg_temp.t('別案場的戶', pg_temp.ins('{"building_id":2,"unit_id":2,"floor":"3F"}'), '對不起來');
select pg_temp.t('沒有的樓層', pg_temp.ins('{"floor":"99F"}'), '對不起來');
select pg_temp.t('戶不屬於棟', pg_temp.ins('{"unit_id":3}'), '對不起來');
select pg_temp.t('缺失內容不屬於工項', pg_temp.ins('{"item_id":3}'), '不屬於所選的工項');
select pg_temp.t('別戶的平面圖', pg_temp.ins('{"plan_id":1,"x":0.5,"y":0.5}'), '平面圖不是這一戶');
select pg_temp.t('位置超出', pg_temp.ins('{"x":1.5,"y":0.5}'), '超出平面圖');
select pg_temp.t('空間必填', pg_temp.ins('{"space_id":null}'), '請選好空間');

create temp table k as select max(id) d from public.defects where client_id is not null;
create function pg_temp.up(p text) returns text language sql as $$ select format('insert into storage.objects(bucket_id,name,owner) values (''photos'',%L,auth.uid())', p) $$;
create function pg_temp.ph(d bigint, kind text, p text) returns text language sql as $$ select format('insert into public.defect_photos(defect_id,kind,path,created_by) values (%s,%L,%L,auth.uid())', d, kind, p) $$;
create function pg_temp.st(d bigint, s text) returns text language sql as $$ select format('update public.defects set %s where id=%s', s, d) $$;
select pg_temp.t('沒上傳檔案不能寫紀錄', pg_temp.ph(d,'after',d||'/a.jpg'), '還沒上傳完成') from k;
select pg_temp.t('上傳檔案', pg_temp.up(d||'/a.jpg'), 'ok') from k;
select pg_temp.t('寫照片紀錄', pg_temp.ph(d,'after',d||'/a.jpg'), 'ok') from k;
select pg_temp.t('同一張重送被擋', pg_temp.ph(d,'after',d||'/a.jpg'), 'defect_photos_path_key') from k;
select pg_temp.t('上傳到不存在的缺失', pg_temp.up('999999/a.jpg'), 'row-level security');
select pg_temp.t('上傳到怪路徑', pg_temp.up('abc/a.jpg'), 'row-level security');
select pg_temp.up(d||'/s0.jpg') as q from k \gexec
select pg_temp.t('待修不能塞簽名', pg_temp.ph(d,'sign',d||'/s0.jpg'), '待簽認') from k;
select pg_temp.t('有紀錄的檔案不能刪', format('delete from storage.objects where name=%L', d||'/a.jpg'), 'rows=0') from k;

select pg_temp.as_u(5);
select pg_temp.t('別案場看不到缺失', format('select 1 from public.defects where id=%s',d), 'rows=0') from k;
select pg_temp.t('別案場不能寫照片紀錄', pg_temp.ph(d,'before',d||'/s0.jpg'), 'row-level security') from k;
select pg_temp.t('別案場看不到檔案', format('select 1 from storage.objects where name=%L', d||'/a.jpg'), 'rows=0') from k;
select pg_temp.t('別案場看不到清單', 'select 1 from public.categories where site_id=1', 'rows=0');
select pg_temp.t('一般帳號不能改清單', 'update public.categories set name=''x'' where site_id=2', 'rows=0');

select pg_temp.as_u(6);
select pg_temp.t('廠商看得到自己的', format('select 1 from public.defects where id=%s',d), 'ok') from k;
select pg_temp.t('廠商看不到別家的', 'select 1 from public.defects where fix_vendor_id=1', 'rows=0');
select pg_temp.t('廠商不能加修繕前照片', pg_temp.ph(d,'before',d||'/s0.jpg'), 'row-level security') from k;
select pg_temp.t('廠商回報修繕完成', pg_temp.st(d,'status=''fixed'''), 'ok') from k;
select pg_temp.t('廠商不能複驗', pg_temp.st(d,'status=''signing'''), '廠商帳號只能') from k;

select pg_temp.as_u(3);
select pg_temp.t('需簽認不能直接結案', pg_temp.st(d,'status=''closed'''), '不允許的狀態') from k;
select pg_temp.t('不能偷填簽認日期', pg_temp.st(d,'signed_date=''2026-01-01'', signed_name=''x'''), 'ok') from k;
select case when signed_date is null and signed_name is null then 'ok 簽認欄位沒被改' else 'BAD 簽認欄位被改' end from public.defects, k where id=d;
select pg_temp.t('進待簽認', pg_temp.st(d,'status=''signing'''), 'ok') from k;
select pg_temp.t('簽名圖', pg_temp.ph(d,'sign',d||'/s0.jpg'), 'ok') from k;
select pg_temp.t('客戶不認可退回', pg_temp.st(d,'status=''todo'''), 'ok') from k;
select pg_temp.t('再修好', pg_temp.st(d,'status=''fixed'''), 'ok') from k;
select pg_temp.t('留下的簽名圖不算簽過', pg_temp.st(d,'status=''closed'''), '不允許的狀態') from k;
select pg_temp.t('再進待簽認', pg_temp.st(d,'status=''signing'''), 'ok') from k;
select pg_temp.t('舊簽名不能結案', pg_temp.st(d,'status=''closed'''), '請客戶在簽名板') from k;
select pg_temp.up(d||'/s1.jpg') as q from k \gexec
select pg_temp.t('新簽名', pg_temp.ph(d,'sign',d||'/s1.jpg'), 'ok') from k;
select pg_temp.t('簽名結案', pg_temp.st(d,'status=''closed'', signed_name=''王先生'''), 'ok') from k;
select pg_temp.t('結案鎖定', pg_temp.st(d,'description=''x'''), '不能修改') from k;

select pg_temp.as_u(2);
select pg_temp.t('重新開案', pg_temp.st(d,'status=''todo'', reopen_reason=''漏修'''), 'ok') from k;
select pg_temp.t('修好', pg_temp.st(d,'status=''fixed'''), 'ok') from k;
select pg_temp.t('簽過的直接結案', pg_temp.st(d,'status=''closed'''), 'ok') from k;
select case when signed_name='王先生' and signed_date=(now() at time zone 'Asia/Taipei')::date then 'ok 簽認人日期保留' else 'BAD 簽認人日期' end from public.defects, k where id=d;
select pg_temp.t('案管理者改自己案場', 'update public.categories set sort=sort where site_id=1', 'ok');
select pg_temp.t('案管理者不能改別案場', 'update public.categories set sort=sort where site_id=2', 'rows=0');
select pg_temp.t('案管理者不能合併廠商', 'select public.merge_list_item(''vendors'',1,2)', '只有總管理者');
select pg_temp.t('案管理者不能合併別案場', 'select public.merge_list_item(''repair_methods'',a.id,b.id) from (select 3 id) a,(select 4 id) b', '只有管理者');
insert into public.spaces(site_id,inspect_type_id,name) values (1,1,'客廳2');
select pg_temp.t('合併空間（含已結案）', format('select public.merge_list_item(''spaces'',1,%s)', id), 'ok') from public.spaces where name='客廳2';
select case when bool_and(s.name='客廳2') and count(*)>1 then 'ok 缺失都改掛' else 'BAD 合併後' end from public.defects d join public.spaces s on s.id=d.space_id where d.site_id=1;

select pg_temp.as_u(1);
insert into public.vendors(name) values ('乙改名');
select pg_temp.t('合併廠商', format('select public.merge_list_item(''vendors'',2,%s)', id), 'ok') from public.vendors where name='乙改名';
select case when v.name='乙改名' then 'ok 廠商帳號跟著換' else 'BAD 廠商帳號' end from public.profiles p join public.vendors v on v.id=p.vendor_id where p.email='v@x';
select case when status='closed' and fix_vendor_id=(select id from public.vendors where name='乙改名') then 'ok 已結案也改掛、狀態不變' else 'BAD' end from public.defects, k where id=d;
select pg_temp.t('合併後鎖定還在', pg_temp.st(d,'description=''x'''), '不能修改') from k;

-- 刪除缺失後清檔案
select pg_temp.as_u(3);
select pg_temp.ins('{"client_id":"22222222-2222-2222-2222-222222222222","space_id":2,"fix_vendor_id":1}') as q \gexec
create temp table k2 as select id d from public.defects where client_id='22222222-2222-2222-2222-222222222222';
select pg_temp.up(d||'/b.jpg') as q from k2 \gexec
select pg_temp.ph(d,'before',d||'/b.jpg') as q from k2 \gexec
select pg_temp.as_u(2);
select pg_temp.t('案管理者刪缺失', format('delete from public.defects where id=%s',d), 'ok') from k2;
select pg_temp.as_u(5);
select pg_temp.t('別案場清不到檔案', format('delete from storage.objects where name=%L', d||'/b.jpg'), 'rows=0') from k2;
select pg_temp.as_u(2);
select pg_temp.t('刪缺失後檔案清得掉', format('delete from storage.objects where name=%L', d||'/b.jpg'), 'ok') from k2;

-- 報告匯入：沒收到回應時同一個人重送，要拿回同一批編號、不能重複建
reset role;
alter table public.report_jobs disable trigger user;
insert into public.report_jobs(site_id,path,file_name,building_id,floor,unit_id,inspect_type_id,status,created_by)
  values (1,'x/report.pdf','report.pdf',1,'8F',1,2,'done','00000000-0000-0000-0000-000000000003');
alter table public.report_jobs enable trigger user;
create temp table jb as select max(id) id, '[{"inspect_type_id":2,"building_id":1,"floor":"8F","unit_id":1,"space_id":2,"category_id":2,"item_id":3},{"inspect_type_id":2,"building_id":1,"floor":"8F","unit_id":1,"space_id":2,"category_id":2,"item_id":3}]'::jsonb rows from public.report_jobs;
create temp table got(k int, ids bigint[]); grant all on jb, got to authenticated;
set role authenticated;
select pg_temp.as_u(3);
insert into got select 1, public.import_report_job(id, rows) from jb;
create temp table cnt as select count(*) n from public.defects;
insert into got select 2, public.import_report_job(id, rows) from jb;
select case when (select ids from got where k=1)=(select ids from got where k=2) and array_length((select ids from got where k=1),1)=2 and (select n from cnt)=(select count(*) from public.defects) then 'ok 重送拿回同一批編號、沒有重複' else 'BAD 報告重送' end;
update public.report_jobs set imported_ids='{1,2}' where id=(select id from jb);
select case when imported_ids=(select ids from got where k=1) then 'ok 匯入編號不能直接改' else 'BAD 匯入編號' end from public.report_jobs where id=(select id from jb);
select pg_temp.t('筆數不同不算重送', format('select public.import_report_job(%s,%L)', id, rows - 0), '已經匯入過了') from jb;
select pg_temp.as_u(1);
select pg_temp.t('別人再匯入會擋', format('select public.import_report_job(%s,%L)', id, rows), '已經匯入過了') from jb;

-- 舊資料本來就對不起來（樓層後來改掉）時，合併清單不能因此卡住；平常的寫入檢查要還在
reset role; update public.buildings set floors='{9F}' where id=1; set role authenticated;
insert into public.spaces(site_id,inspect_type_id,name) values (1,1,'全室2');
select pg_temp.t('舊資料對不起來也能合併', format('select public.merge_list_item(''spaces'',2,%s)', id), 'ok') from public.spaces where name='全室2';
select pg_temp.t('合併完檢查有恢復', pg_temp.ins(jsonb_build_object('space_id',(select id from public.spaces where name='全室2'))), '對不起來');
reset role; update public.buildings set floors='{8F}' where id=1; set role authenticated;

reset role; update public.profiles set active=false where email='u@x'; set role authenticated;
select pg_temp.as_u(3);
select pg_temp.t('停用帳號看不到缺失', 'select 1 from public.defects', 'rows=0');
select pg_temp.t('停用帳號看不到清單', 'select 1 from public.items', 'rows=0');
reset role; set role anon;
select set_config('test.uid','',false);
select pg_temp.t('未登入不能合併', 'select public.merge_list_item(''vendors'',1,2)', 'permission denied');
