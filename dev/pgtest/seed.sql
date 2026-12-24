\set ON_ERROR_STOP 1
insert into auth.users(id,email) values ('00000000-0000-0000-0000-000000000001','boss@x'),('00000000-0000-0000-0000-000000000002','sa@x'),('00000000-0000-0000-0000-000000000003','u@x'),('00000000-0000-0000-0000-000000000004','new@x');
update public.profiles set role='user', active=true;
update public.profiles set role='admin' where email='boss@x';
update public.profiles set active=false, pending=true where email='new@x';
insert into public.sites(name,sort) values ('武東二段',1),('平實公宅',2),('空案場',3);
insert into public.user_sites(user_id,site_id) values ('00000000-0000-0000-0000-000000000002',1),('00000000-0000-0000-0000-000000000002',2),('00000000-0000-0000-0000-000000000003',1),('00000000-0000-0000-0000-000000000003',2);
insert into public.inspect_types(site_id,name,need_sign) values (1,'自主檢查',false),(1,'驗交屋',true);
insert into public.categories(site_id,name) values (1,'油漆'),(1,'泥作');
insert into public.items(category_id,name,zone_id) values (1,'裂縫',1),(1,'裂縫',2),(2,'空心',1);
insert into public.repair_methods(site_id,name) values (1,'修補'),(1,'更換');
insert into public.spaces(site_id,inspect_type_id,name) values (1,1,'客廳'),(1,1,'全室');
insert into public.vendors(name) values ('甲'),('乙');
insert into public.category_vendors(category_id,vendor_id,sort) values (1,1,1),(2,2,1);
insert into public.buildings(site_id,name,floors) values (1,'A棟','{8F}'),(2,'Z棟','{3F}');
insert into public.units(building_id,code) values (1,'A1'),(2,'Z1');
insert into public.unit_spaces values (2,1);
insert into public.plans(unit_id,path) values (2,'u2-Z1_1.png');
insert into public.plan_spaces(plan_id,space_id,x,y) values (1,1,0.5,0.5);
select public.copy_site_lists(1,2);   -- 平實公宅拿一份武東二段的清單
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
insert into public.defects(site_id,inspect_type_id,building_id,floor,unit_id,space_id,category_id,item_id,repair_method_id,fix_vendor_id,created_by)
 values (1,1,1,'8F',1,1,1,1,1,1,'00000000-0000-0000-0000-000000000001'),(1,1,1,'8F',1,1,2,3,1,2,'00000000-0000-0000-0000-000000000001'),
        ((select 2),(select id from public.inspect_types where site_id=2 and name='驗交屋'),2,'3F',2,(select id from public.spaces where site_id=2 and name='客廳'),
         (select id from public.categories where site_id=2 and name='油漆'),(select i.id from public.items i join public.categories c on c.id=i.category_id where c.site_id=2 and c.name='油漆' and i.zone_id=2),
         (select id from public.repair_methods where site_id=2 and name='更換'),1,'00000000-0000-0000-0000-000000000001');
select set_config('test.uid','',false);
