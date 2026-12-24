update public.user_sites set is_admin=true where user_id='00000000-0000-0000-0000-000000000002' and site_id=1;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
set role authenticated;
-- 案管理者：site1 可改，site2 不行
update public.categories set name='油漆工程' where site_id=1 and name='油漆';
update public.categories set name='油漆工程' where site_id=2 and name='油漆';
select site_id,name from categories order by site_id,id;
insert into public.categories(site_id,name) values (1,'新工項');
do $$ begin insert into public.categories(site_id,name) values (2,'X'); raise notice 'BAD site2 insert'; exception when others then raise notice 'ok site2 blocked: %', sqlerrm; end $$;
insert into public.items(category_id,name) values ((select id from categories where site_id=1 and name='新工項'),'其他缺失');
select site_id,name from items where name='其他缺失';
insert into public.vendors(name) values ('丙');
update public.vendors set name='甲2' where name='甲';
select name from vendors order by id;
-- 帳號：開通待開通的人、加到 site1；不能設成管理者
update public.profiles set active=true, pending=false where email='new@x';
select email,active from profiles where email='new@x';
insert into public.user_sites(user_id,site_id) values ('00000000-0000-0000-0000-000000000004',1);
do $$ begin insert into public.user_sites(user_id,site_id) values ('00000000-0000-0000-0000-000000000004',2); raise notice 'BAD site2'; exception when others then raise notice 'ok site2 add blocked: %', sqlerrm; end $$;
do $$ begin update public.profiles set role='admin' where email='new@x'; raise notice 'BAD admin'; exception when others then raise notice 'ok admin blocked: %', sqlerrm; end $$;
-- u@x 同時在 site2（我不是案管理者）→ 不能改他
update public.profiles set active=false where email='u@x';
select email,active from profiles where email='u@x';
do $$ begin update public.user_sites set is_admin=true where user_id='00000000-0000-0000-0000-000000000004'; raise notice 'rows %', (select count(*) from user_sites where is_admin and user_id='00000000-0000-0000-0000-000000000004'); end $$;
-- 缺失：site2 的選項不能用在 site1
do $$ begin update public.defects set category_id=(select id from categories where site_id=2 limit 1) where id=1; raise notice 'BAD cross'; exception when others then raise notice 'ok cross blocked: %', sqlerrm; end $$;
-- 結案後重新開案
reset role;
