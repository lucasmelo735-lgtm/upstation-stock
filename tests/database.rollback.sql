-- Integration test: synthetic fixtures are rolled back, never real inventory.
begin;
do $$
declare admin_uid uuid:=gen_random_uuid(); staff_uid uuid:=gen_random_uuid(); r jsonb; token text; pid uuid; l1 uuid; l2 uuid; payload jsonb; fails boolean; total numeric;
begin
 if has_function_privilege('anon','public.stock_api(jsonb)','EXECUTE') or has_table_privilege('authenticated','stock_private.products','SELECT') or has_function_privilege('authenticated','stock_private.run(jsonb,uuid,text,text,boolean)','EXECUTE') or has_function_privilege('authenticated','public.stock_invite_info(text)','EXECUTE') then raise exception 'API permissions unsafe'; end if;
 r:=stock_private.agent(jsonb_build_object('kind','invite','op',gen_random_uuid(),'email','stock-test-admin@example.invalid','name','Admin test','role','admin')); token:=r->>'token';
 insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data) values(admin_uid,'stock-test-admin@example.invalid',now(),jsonb_build_object('stock_invite_hash',encode(sha256(convert_to(token,'UTF8')),'hex')));
 if not exists(select 1 from stock_private.team where user_id=admin_uid and invite_hash is null) then raise exception 'Invite failed'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',admin_uid,'role','authenticated')::text,true);
 r:=public.stock_api(jsonb_build_object('kind','me')); if r->>'role'<>'admin' then raise exception 'Admin denied'; end if;
 r:=public.stock_api(jsonb_build_object('kind','invite','op',gen_random_uuid(),'email','stock-test-staff@example.invalid','name','Staff test','role','staff')); token:=r->>'token';
 insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data) values(staff_uid,'stock-test-staff@example.invalid',now(),jsonb_build_object('stock_invite_hash',encode(sha256(convert_to(token,'UTF8')),'hex')));
 perform public.stock_api(jsonb_build_object('kind','rack','op',gen_random_uuid(),'code','G99999','total',38,'layout','fasterr38'));
 perform public.stock_api(jsonb_build_object('kind','box','op',gen_random_uuid(),'code','C99999'));
 select id into l1 from stock_private.locations where code='G99999-001';select id into l2 from stock_private.locations where code='C99999';
 r:=public.stock_api(jsonb_build_object('kind','product','op',gen_random_uuid(),'code','TEST-ROLLBACK','name','Test','category','CI','unit','un','location_id',l1));pid:=(r->>'id')::uuid;
 perform public.stock_api(jsonb_build_object('kind','count','op',gen_random_uuid(),'product_id',pid,'location_id',l1,'qty',10,'note','Contagem de teste'));
 perform set_config('request.jwt.claims',jsonb_build_object('sub',staff_uid,'role','authenticated')::text,true);
 payload:=jsonb_build_object('kind','withdraw','op',gen_random_uuid(),'product_id',pid,'location_id',l1,'qty',3,'os','T-01');
 r:=public.stock_api(payload); perform public.stock_api(payload);
 if (select qty from stock_private.balances where product_id=pid and location_id=l1)<>7 then raise exception 'Idempotency failed'; end if;
 fails:=false;begin perform public.stock_api(payload||jsonb_build_object('op',gen_random_uuid(),'qty',8)); exception when others then fails:=true; end; if not fails then raise exception 'Overdraw accepted'; end if;
 fails:=false;begin perform public.stock_api(jsonb_build_object('kind','invite','op',gen_random_uuid(),'email','illegal@example.invalid','name','bad','role','admin')); exception when insufficient_privilege then fails:=true; end; if not fails then raise exception 'Staff escalated'; end if;
 perform public.stock_api(payload||jsonb_build_object('kind','return','op',gen_random_uuid(),'qty',1));
 fails:=false;begin perform public.stock_api(payload||jsonb_build_object('kind','return','op',gen_random_uuid(),'qty',3)); exception when others then fails:=true; end; if not fails then raise exception 'Excessive return accepted'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',admin_uid,'role','authenticated')::text,true);
 perform public.stock_api(jsonb_build_object('kind','transfer','op',gen_random_uuid(),'product_id',pid,'location_id',l1,'destination_id',l2,'qty',4));
 select sum(qty) into total from stock_private.balances where product_id=pid;
 if total<>8 or (select qty from stock_private.balances where product_id=pid and location_id=l2)<>4 then raise exception 'Transfer failed'; end if;
 perform public.stock_api(jsonb_build_object('kind','member_edit','op',gen_random_uuid(),'id',(select id from stock_private.team where user_id=staff_uid),'active',false));
 perform set_config('request.jwt.claims',jsonb_build_object('sub',staff_uid,'role','authenticated')::text,true);
 fails:=false;begin perform public.stock_api(jsonb_build_object('kind','snapshot')); exception when insufficient_privilege then fails:=true; end; if not fails then raise exception 'Disabled member accessed data'; end if;
end $$;
select 'OK: invite, roles, stock, idempotency, overdraw, return, transfer and revoked access' as result;
rollback;
