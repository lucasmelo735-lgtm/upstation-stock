-- Single-site UPStation Stock. All business tables are private.
create schema stock_private;
revoke all on schema stock_private from public, anon, authenticated, service_role;
create table stock_private.team(
 id uuid primary key default gen_random_uuid(), email text not null unique check(email=lower(trim(email)) and length(email)<=254),
 name text not null check(length(trim(name)) between 1 and 120), role text not null check(role in ('admin','staff')),
 user_id uuid unique references auth.users(id) on delete set null, active boolean not null default true,
 invite_hash text unique, invite_expires timestamptz, created_at timestamptz not null default now()
);
create table stock_private.locations(
 id uuid primary key default gen_random_uuid(), code text not null unique check(length(code) between 1 and 30),
 kind text not null check(kind in ('drawer','box')), rack text, position integer, total integer, layout text,
 description text not null default '', active boolean not null default true,
 check ((kind='box' and rack is null and position is null and total is null and layout is null)
 or (kind='drawer' and rack is not null and position between 1 and total and total between 1 and 500 and layout in ('grid','fasterr38')))
);
create unique index locations_rack_position on stock_private.locations(rack,position) where kind='drawer';
create table stock_private.products(
 id uuid primary key default gen_random_uuid(), code text not null check(length(trim(code)) between 1 and 100),
 name text not null check(length(trim(name)) between 1 and 200), category text not null check(length(category) between 1 and 100),
 unit text not null check(unit in ('un','g','ml','m','rolo')), minimum numeric(14,3) not null default 0 check(minimum>=0),
 spec text not null default '', compat text not null default '', aliases text not null default '',
 condition text not null default 'Novo' check(condition in ('Novo','Usado','Retirado de sucata','Misto')),
 archived boolean not null default false, updated_at timestamptz not null default now()
);
create unique index products_code_unique on stock_private.products(lower(trim(code)));
create table stock_private.photos(product_id uuid primary key references stock_private.products(id), photo text not null check(length(photo)<=180000 and photo ~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$'));
create table stock_private.balances(
 product_id uuid not null references stock_private.products(id), location_id uuid not null references stock_private.locations(id),
 qty numeric(14,3) check(qty>=0), primary key(product_id,location_id)
);
create index balances_location on stock_private.balances(location_id);
create table stock_private.moves(
 id bigint generated always as identity primary key, op uuid not null, kind text not null,
 product_id uuid not null references stock_private.products(id), location_id uuid not null references stock_private.locations(id),
 before_qty numeric(14,3), after_qty numeric(14,3) not null check(after_qty>=0), qty numeric(14,3) not null,
 actor_id uuid, actor_name text not null, source text not null, os text not null default '', note text not null default '',
 created_at timestamptz not null default now()
);
create index moves_actor_product_os on stock_private.moves(actor_id,product_id,os);
create index moves_created on stock_private.moves(created_at desc,id desc);
create table stock_private.receipts(op uuid primary key, actor text not null, payload_hash text not null, result jsonb not null, created_at timestamptz not null default now());
create table stock_private.audit(id bigint generated always as identity primary key, at timestamptz not null default now(), actor_id uuid, actor_name text not null, source text not null, entity text not null, action text not null, record jsonb not null);
create index audit_at on stock_private.audit(at desc,id desc);
do $$ declare t text; begin
 foreach t in array array['team','locations','products','photos','balances','moves','receipts','audit'] loop
 execute format('alter table stock_private.%I enable row level security',t);
 end loop;
end $$;
revoke all on all tables in schema stock_private from public,anon,authenticated,service_role;
revoke all on all sequences in schema stock_private from public,anon,authenticated,service_role;
alter default privileges in schema stock_private revoke execute on functions from public;
-- Keep audit entries free of invite hashes and photos. Direct SQL admin edits are also recorded.
create function stock_private.audit_row() returns trigger language plpgsql set search_path='' as $$
declare rowdata jsonb; who text; src text; actor uuid;
begin
 rowdata:=case when tg_op='DELETE' then to_jsonb(old) else to_jsonb(new) end;
 rowdata:=rowdata-'invite_hash'-'photo';
 who:=coalesce(nullif(current_setting('stock.actor_name',true),''),'Administração SQL ('||session_user||')');
 src:=coalesce(nullif(current_setting('stock.source',true),''),'sql');
 actor:=nullif(current_setting('stock.actor_id',true),'')::uuid;
 insert into stock_private.audit(actor_id,actor_name,source,entity,action,record)
 values(actor,who,src,tg_table_name,tg_op,rowdata);
 if tg_op='DELETE' then return old; end if; return new;
end $$;
do $$ declare t text; begin
 foreach t in array array['team','locations','products','photos','balances','moves'] loop
 execute format('create trigger audit_change after insert or update or delete on stock_private.%I for each row execute function stock_private.audit_row()',t);
 end loop;
end $$;
-- Trusted invite redemption only via auth admin API. User metadata cannot grant access.
create function stock_private.redeem_invite() returns trigger language plpgsql security definer set search_path='' as $$
declare h text; n int;
begin
 h:=new.raw_app_meta_data->>'stock_invite_hash';
 if h is null then return new; end if;
 if new.email_confirmed_at is null then raise exception 'Convite inválido'; end if;
 perform set_config('stock.actor_name','Cadastro por convite',true);
 perform set_config('stock.source','invite',true);
 perform set_config('stock.actor_id',new.id::text,true);
 update stock_private.team set user_id=new.id, invite_hash=null, invite_expires=null
 where invite_hash=h and active and user_id is null and invite_expires>now() and email=lower(new.email);
 get diagnostics n=row_count;
 if n<>1 then raise exception 'Convite inválido ou expirado'; end if;
 return new;
end $$;
create trigger stock_redeem_invite after insert on auth.users for each row execute function stock_private.redeem_invite();
create function stock_private.invite_info(h text) returns jsonb language sql security definer set search_path='' as $$
 select jsonb_build_object('email',email) from stock_private.team where invite_hash=h and active and user_id is null and invite_expires>now()
$$;
create function public.stock_invite_info(h text) returns jsonb language sql security invoker set search_path='' as $$select stock_private.invite_info(h)$$;
revoke all on function public.stock_invite_info(text) from public,anon,authenticated;
grant usage on schema stock_private to service_role;
grant execute on function stock_private.invite_info(text),public.stock_invite_info(text) to service_role;
-- All mutations serialize at the product row (or team advisory lock); replay-safe operation UUID.
create function stock_private.run(a jsonb, uid uuid, actor text, src text, admin boolean) returns jsonb language plpgsql set search_path='' as $$
declare k text:=a->>'kind'; op_id uuid; key text; ph text; oldrec stock_private.receipts%rowtype;
 p stock_private.products%rowtype; l stock_private.locations%rowtype; t stock_private.team%rowtype;
 pid uuid; lid uuid; dest uuid; q numeric; prev numeric; nextq numeric; destprev numeric; used numeric; osnum text; noteval text;
 n int; i int; prefix text; layoutname text; token text; result jsonb; emailval text; rowval jsonb; r jsonb; totalqty numeric;
begin
 if k is null then raise exception 'Operação inválida'; end if;
 if k='snapshot' then
  return jsonb_build_object('version','0.4.0','products',coalesce((select jsonb_agg(to_jsonb(p0)||jsonb_build_object('has_photo',f.product_id is not null) order by p0.code) from stock_private.products p0 left join stock_private.photos f on f.product_id=p0.id where not p0.archived or admin),'[]'),
    'locations',coalesce((select jsonb_agg(to_jsonb(l0) order by l0.code) from stock_private.locations l0 where l0.active or admin),'[]'),
    'balances',coalesce((select jsonb_agg(to_jsonb(b)) from stock_private.balances b join stock_private.products pp on pp.id=b.product_id where not pp.archived or admin),'[]'));
 elsif k='photos' then
  if jsonb_typeof(a->'ids') is distinct from 'array' or jsonb_array_length(a->'ids')>48 then raise exception 'Limite de fotos'; end if;
  return coalesce((select jsonb_object_agg(f.product_id::text,f.photo) from stock_private.photos f join stock_private.products pp on pp.id=f.product_id where (not pp.archived or admin) and f.product_id in(select jsonb_array_elements_text(a->'ids')::uuid)),'{}');
 elsif k='history' then
  return coalesce((select jsonb_agg(to_jsonb(m) order by m.id desc) from (select m0.*,pp.code product_code,ll.code location_code from stock_private.moves m0 join stock_private.products pp on pp.id=m0.product_id join stock_private.locations ll on ll.id=m0.location_id where (admin or m0.actor_id=uid) order by m0.id desc limit 200 offset greatest(0,least(1000000,coalesce((a->>'offset')::int,0)))) m),'[]');
 elsif k='team' and admin then
  return coalesce((select jsonb_agg(to_jsonb(x)-'invite_hash' order by x.name) from stock_private.team x),'[]');
 elsif k='audit' and admin then
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.id desc) from (select * from stock_private.audit order by id desc limit 200 offset greatest(0,least(1000000,coalesce((a->>'offset')::int,0)))) x),'[]');
 elsif k='backup' and admin then
  return jsonb_build_object('version','0.4.0','at',now(),'products',coalesce((select jsonb_agg(to_jsonb(x)) from stock_private.products x),'[]'),'locations',coalesce((select jsonb_agg(to_jsonb(x)) from stock_private.locations x),'[]'),'balances',coalesce((select jsonb_agg(to_jsonb(x)) from stock_private.balances x),'[]'),'photos',coalesce((select jsonb_agg(to_jsonb(x)) from stock_private.photos x),'[]'),'moves',coalesce((select jsonb_agg(to_jsonb(x)) from stock_private.moves x),'[]'),'team',coalesce((select jsonb_agg(to_jsonb(x)-'invite_hash') from stock_private.team x),'[]'),'audit',coalesce((select jsonb_agg(to_jsonb(x)) from stock_private.audit x),'[]'));
 end if;
 if not admin and k not in ('withdraw','return') then raise exception 'Acesso administrativo necessário' using errcode='42501'; end if;
 op_id:=(a->>'op')::uuid; if op_id is null then raise exception 'Identificador obrigatório'; end if;
 key:=coalesce(uid::text,src||':'||actor); ph:=encode(sha256(convert_to(a::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(op_id::text,0));
 select * into oldrec from stock_private.receipts where op=op_id;
 if found then
  if oldrec.actor<>key or oldrec.payload_hash<>ph then raise exception 'Operação já utilizada'; end if;
  -- Invitation secrets are never persisted in receipts. Generate a new operation if response was lost.
  return oldrec.result;
 end if;
 perform set_config('stock.actor_id',coalesce(uid::text,''),true);
 perform set_config('stock.actor_name',actor,true); perform set_config('stock.source',src,true);
 result:='{"ok":true}'::jsonb;
 if k='invite' then
  perform pg_advisory_xact_lock(hashtextextended('stock-team',0));
  emailval:=lower(trim(a->>'email')); if emailval is null or emailval !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then raise exception 'E-mail inválido'; end if;
  select * into t from stock_private.team where email=emailval for update;
  if found and t.user_id is not null then raise exception 'Usuário já cadastrado'; end if;
  if exists(select 1 from auth.users where lower(email)=emailval) then raise exception 'Conta Auth já existe; solicite vinculação administrativa'; end if;
  token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
  insert into stock_private.team(email,name,role,invite_hash,invite_expires,active) values(emailval,trim(a->>'name'),coalesce(a->>'role','staff'),encode(sha256(convert_to(token,'UTF8')),'hex'),now()+interval '7 days',true)
  on conflict(email) do update set name=excluded.name,role=excluded.role,invite_hash=excluded.invite_hash,invite_expires=excluded.invite_expires,active=true;
  result:=result||jsonb_build_object('token',token,'email',emailval);
 elsif k='member_edit' then
  perform pg_advisory_xact_lock(hashtextextended('stock-team',0));
  select * into t from stock_private.team where id=(a->>'id')::uuid for update; if not found then raise exception 'Funcionário não encontrado'; end if;
  if t.user_id=uid then raise exception 'Não altere seu próprio acesso'; end if;
  if t.role='admin' and t.active and (not coalesce((a->>'active')::boolean,t.active) or coalesce(a->>'role',t.role)<>'admin') and not exists(select 1 from stock_private.team where active and role='admin' and user_id is not null and id<>t.id) then raise exception 'Mantenha outro administrador ativo'; end if;
  update stock_private.team set name=coalesce(nullif(trim(a->>'name'),''),name),role=coalesce(a->>'role',role),active=coalesce((a->>'active')::boolean,active),invite_hash=case when a->>'active'='false' then null else invite_hash end,invite_expires=case when a->>'active'='false' then null else invite_expires end where id=t.id;
 elsif k='rack' then
  prefix:=upper(trim(a->>'code')); n:=(a->>'total')::int; layoutname:=coalesce(a->>'layout','grid');
  if prefix is null or prefix !~ '^G[0-9]{2,5}$' or n is null or n not between 1 and 500 or layoutname not in ('grid','fasterr38') or (layoutname='fasterr38' and n<>38) then raise exception 'Gaveteiro inválido (ex.: G01)'; end if;
  if exists(select 1 from stock_private.locations where rack=prefix) then raise exception 'Gaveteiro já existe'; end if;
  for i in 1..n loop
   insert into stock_private.locations(code,kind,rack,position,total,layout,description) values(prefix||'-'||lpad(i::text,3,'0'),'drawer',prefix,i,n,layoutname,left(coalesce(a->>'description',''),250));
  end loop;
 elsif k='box' then
  prefix:=upper(trim(a->>'code')); if prefix is null or prefix !~ '^C[0-9]{2,5}$' then raise exception 'Caixa inválida (ex.: C01)'; end if;
  insert into stock_private.locations(code,kind,description) values(prefix,'box',left(coalesce(a->>'description',''),250));
 elsif k='location_edit' then
  select * into l from stock_private.locations where id=(a->>'id')::uuid for update; if not found then raise exception 'Local inexistente'; end if;
  if a->>'active'='false' and exists(select 1 from stock_private.balances where location_id=l.id and (qty is null or qty>0)) then raise exception 'Transfira ou confira o conteúdo antes de desativar'; end if;
  update stock_private.locations set description=left(coalesce(a->>'description',description),250),active=coalesce((a->>'active')::boolean,active) where id=l.id;
 elsif k='product' then
  pid:=coalesce(nullif(a->>'id','')::uuid,gen_random_uuid());
  select * into p from stock_private.products where id=pid for update;
  if found and p.unit<>a->>'unit' and exists(select 1 from stock_private.balances where product_id=pid and qty is not null) then raise exception 'Unidade não pode mudar após contagem'; end if;
  insert into stock_private.products(id,code,name,category,unit,minimum,spec,compat,aliases,condition) values(pid,trim(a->>'code'),trim(a->>'name'),trim(a->>'category'),a->>'unit',coalesce((a->>'minimum')::numeric,0),left(coalesce(a->>'spec',''),2000),left(coalesce(a->>'compat',''),2000),left(coalesce(a->>'aliases',''),1000),coalesce(a->>'condition','Novo'))
  on conflict(id) do update set code=excluded.code,name=excluded.name,category=excluded.category,unit=excluded.unit,minimum=excluded.minimum,spec=excluded.spec,compat=excluded.compat,aliases=excluded.aliases,condition=excluded.condition,updated_at=now();
  if a?'photo' then
   if a->>'photo' is null or a->>'photo'='' then delete from stock_private.photos where product_id=pid;
   else insert into stock_private.photos values(pid,a->>'photo') on conflict(product_id) do update set photo=excluded.photo; end if;
  end if;
  if nullif(a->>'location_id','') is not null then
   select * into l from stock_private.locations where id=(a->>'location_id')::uuid for share; if not found or not l.active then raise exception 'Local inativo'; end if;
   insert into stock_private.balances(product_id,location_id) values(pid,l.id) on conflict do nothing;
  end if;
  result:=result||jsonb_build_object('id',pid);
 elsif k='archive' then
  pid:=(a->>'id')::uuid; select * into p from stock_private.products where id=pid for update; if not found then raise exception 'Peça inexistente'; end if;
  if coalesce((a->>'archived')::boolean,true) and exists(select 1 from stock_private.balances where product_id=pid and (qty is null or qty>0)) then raise exception 'Zere ou confira o saldo antes de arquivar'; end if;
  update stock_private.products set archived=coalesce((a->>'archived')::boolean,true),updated_at=now() where id=pid;
 elsif k in ('count','entry','loss','withdraw','return','transfer') then
  pid:=(a->>'product_id')::uuid; lid:=(a->>'location_id')::uuid; q:=(a->>'qty')::numeric;
  select * into p from stock_private.products where id=pid for update; if not found or p.archived then raise exception 'Peça inexistente ou arquivada'; end if;
  select * into l from stock_private.locations where id=lid for share; if not found or not l.active then raise exception 'Local inativo'; end if;
  if q is null or q::text in ('NaN','Infinity','-Infinity') or q<0 or (k<>'count' and q<=0) or q>=100000000000 or round(q,3)<>q or (p.unit in ('un','rolo') and trunc(q)<>q) then raise exception 'Quantidade inválida'; end if;
  osnum:=left(trim(coalesce(a->>'os','')),80); noteval:=left(trim(coalesce(a->>'note','')),600);
  if k='withdraw' and osnum='' and noteval='' then raise exception 'Informe OS ou motivo de uso interno'; end if;
  if k='return' and osnum='' then raise exception 'Informe a OS original'; end if;
  if k in ('loss','count') and noteval='' then raise exception 'Informe o motivo'; end if;
  select qty into prev from stock_private.balances where product_id=pid and location_id=lid;
  if not found then
   if k in ('count','entry') then insert into stock_private.balances(product_id,location_id,qty) values(pid,lid,null); prev:=null;
   else raise exception 'Peça não cadastrada no local'; end if;
  end if;
  if prev is null and k not in ('count') then raise exception 'Faça a contagem inicial neste local'; end if;
  if k='count' then nextq:=q;
  elsif k in ('entry','return') then nextq:=prev+q;
  else nextq:=prev-q; end if;
  if nextq<0 then raise exception 'Saldo insuficiente'; end if;
  if k='return' then
   select coalesce(sum(case when kind='withdraw' then qty else -qty end),0) into used from stock_private.moves where actor_id=uid and product_id=pid and os=osnum and kind in ('withdraw','return');
   if uid is null or q>used then raise exception 'Devolução superior às suas retiradas nesta OS'; end if;
  end if;
  if k='transfer' then
   dest:=(a->>'destination_id')::uuid; if dest is null or dest=lid then raise exception 'Destino inválido'; end if;
   select * into l from stock_private.locations where id=dest for share; if not found or not l.active then raise exception 'Destino inativo'; end if;
   select qty into destprev from stock_private.balances where product_id=pid and location_id=dest;
   if not found then insert into stock_private.balances values(pid,dest,0); destprev:=0; end if;
   if destprev is null then raise exception 'Confira primeiro o saldo de destino'; end if;
   update stock_private.balances set qty=destprev+q where product_id=pid and location_id=dest;
   insert into stock_private.moves(op,kind,product_id,location_id,before_qty,after_qty,qty,actor_id,actor_name,source,os,note) values(op_id,'transfer_in',pid,dest,destprev,destprev+q,q,uid,actor,src,osnum,noteval);
  end if;
  update stock_private.balances set qty=nextq where product_id=pid and location_id=lid;
  insert into stock_private.moves(op,kind,product_id,location_id,before_qty,after_qty,qty,actor_id,actor_name,source,os,note) values(op_id,case when k='transfer' then 'transfer_out' else k end,pid,lid,prev,nextq,case when k='count' then abs(q-coalesce(prev,0)) else q end,uid,actor,src,osnum,noteval);
  result:=result||jsonb_build_object('qty',nextq);
 else raise exception 'Operação desconhecida'; end if;
 insert into stock_private.receipts values(op_id,key,ph,result-'token',now());
 return result;
end $$;
-- This definer lives in an unexposed schema. The public wrapper is invoker-only.
create function stock_private.api(a jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); t stock_private.team%rowtype;
begin
 if u is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then raise exception 'Autenticação necessária' using errcode='42501'; end if;
 select tt.* into t from stock_private.team tt join auth.users au on au.id=tt.user_id where tt.user_id=u and tt.active and au.email_confirmed_at is not null and lower(au.email)=tt.email;
 if not found then raise exception 'Acesso não autorizado ou desativado' using errcode='42501'; end if;
 if a->>'kind'='me' then return jsonb_build_object('id',u,'name',t.name,'email',t.email,'role',t.role); end if;
 return stock_private.run(a,u,t.name,'web',t.role='admin');
end $$;
create function public.stock_api(a jsonb) returns jsonb language sql security invoker set search_path='' as $$ select stock_private.api(a) $$;
revoke all on function public.stock_api(jsonb) from public,anon,service_role;
grant usage on schema stock_private to authenticated;
grant execute on function public.stock_api(jsonb), stock_private.api(jsonb) to authenticated;
-- Maintenance by PostgreSQL owner only, through the same movement rules and audit.
create function stock_private.agent(a jsonb) returns jsonb language sql set search_path='' as $$ select stock_private.run(a,null,'ChatGPT / Administração','agent',true) $$;
revoke all on function stock_private.run(jsonb,uuid,text,text,boolean),stock_private.agent(jsonb),stock_private.audit_row(),stock_private.redeem_invite() from public,anon,authenticated,service_role;
revoke all on function stock_private.invite_info(text) from public,anon,authenticated;
notify pgrst,'reload schema';

revoke all on function stock_private.api(jsonb) from public,anon,service_role;
