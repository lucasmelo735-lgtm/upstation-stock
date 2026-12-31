-- UPStation Stock 0.1.0. Execute once in a NEW dedicated Supabase project.
-- No sample inventory. No direct access to base tables from the browser.
begin;
create schema if not exists stock_private;
revoke all on schema stock_private from public, anon, authenticated;
create table stock_private.shops(id text primary key, name text not null);
insert into stock_private.shops values ('UP','UPStation'),('WI','W Info');
create table stock_private.memberships(
  user_id uuid not null references auth.users(id) on delete cascade,
  shop text not null references stock_private.shops(id),
  role text not null check(role in ('admin','staff')),
  primary key(user_id,shop)
);
create table stock_private.locations(shop text references stock_private.shops(id), code text, name text not null, primary key(shop,code));
insert into stock_private.locations select id,'SEM-LOCAL','Triagem / caixas ainda não organizadas' from stock_private.shops;
create table stock_private.items(
  id uuid primary key, shop text not null references stock_private.shops(id),
  doc jsonb not null,
  check((doc->>'id')::uuid=id and doc->>'shop'=shop),
  check((doc->>'qty')::numeric>=0)
);
create unique index stock_unique_active on stock_private.items(shop,lower(doc->>'code'),(doc->>'location'),(doc->>'condition')) where not (doc->>'archived')::boolean;
create table stock_private.moves(id uuid primary key, item_id uuid not null references stock_private.items(id), shop text not null references stock_private.shops(id), at timestamptz not null default clock_timestamp(), doc jsonb not null);
create index stock_moves_shop_time on stock_private.moves(shop,at desc);
create table stock_private.operations(id uuid primary key, payload jsonb not null, actor text not null, applied_at timestamptz default now());
alter table stock_private.shops enable row level security;
alter table stock_private.memberships enable row level security;
alter table stock_private.locations enable row level security;
alter table stock_private.items enable row level security;
alter table stock_private.moves enable row level security;
alter table stock_private.operations enable row level security;
revoke all on all tables in schema stock_private from public, anon, authenticated;
create function stock_private.allowed(p_user uuid,p_shop text,p_admin boolean,p_agent boolean) returns boolean
language sql stable set search_path='' as $$
 select exists(select 1 from stock_private.shops s where s.id=p_shop)
 and (p_agent or exists(select 1 from stock_private.memberships m where m.user_id=p_user and m.shop=p_shop and (not p_admin or m.role='admin')));
$$;
create function stock_private.quantity(v text,u text,zero_ok boolean) returns numeric
language plpgsql immutable set search_path='' as $$
declare n numeric;
begin
 if v is null or btrim(v)='' then raise exception 'Informe a quantidade'; end if;
 n:=v::numeric;
 if n::text in ('NaN','Infinity','-Infinity') or n<0 or n>1000000000 or (not zero_ok and n=0) or round(n,3)<>n or (u in ('un','rolo') and trunc(n)<>n) then
 raise exception 'Quantidade inválida para a unidade'; end if;
 return n;
end $$;
create function stock_private.write_move(i jsonb,t text,d numeric,n text,o text,who text,op uuid,details jsonb default null) returns void
language plpgsql set search_path='' as $$
declare ts timestamptz:=clock_timestamp();
begin
 insert into stock_private.moves(id,item_id,shop,at,doc)
 values(op,(i->>'id')::uuid,i->>'shop',ts,
 jsonb_build_object('id',op,'item_id',i->>'id','shop',i->>'shop','code',i->>'code','name',i->>'name','location',i->>'location','type',t,'delta',d,'balance',(i->>'qty')::numeric,'note',left(coalesce(n,''),600),'os',left(coalesce(o,''),80),'actor',left(who,120),'at',ts,'details',details));
end $$;
create function stock_private.clean_item(raw jsonb,old jsonb default null) returns jsonb
language plpgsql set search_path='' as $$
declare r jsonb; u text; s text; loc text; counted boolean; cost numeric; q numeric; mn numeric;
begin
 u:=coalesce(old->>'unit',raw->>'unit'); s:=coalesce(old->>'shop',upper(btrim(raw->>'shop')));
 loc:=upper(left(btrim(coalesce(nullif(raw->>'location',''),'SEM-LOCAL')),60));
 if u is null or u not in ('un','g','ml','m','rolo') or coalesce(raw->>'category','') not in ('CI / DrMOS','MOSFET / transistor','Capacitor','Resistor','Diodo','Indutor','Conector','Fusível / proteção','Cristal / oscilador','Memória / BGA','Insumo','Peça mecânica','Outro') or coalesce(raw->>'condition','') not in ('Novo','Recuperado testado','A verificar') then raise exception 'Categoria, condição ou unidade inválida'; end if;
 if coalesce(btrim(raw->>'code'),'')='' or coalesce(btrim(raw->>'name'),'')='' then raise exception 'Informe código e descrição'; end if;
 if not exists(select 1 from stock_private.locations l where l.shop=s and l.code=loc) then raise exception 'Localização inexistente nesta loja'; end if;
 counted:=coalesce((old->>'counted')::boolean,(raw->>'counted')::boolean,false);
 q:=case when old is not null then (old->>'qty')::numeric when counted then stock_private.quantity(coalesce(raw->>'qty','0'),u,true) else 0 end;
 mn:=stock_private.quantity(coalesce(raw->>'min','0'),u,true);
 cost:=nullif(raw->>'cost','')::numeric;
 if cost is not null and (cost::text in ('NaN','Infinity','-Infinity') or cost<0 or cost>1000000000) then raise exception 'Custo inválido'; end if;
 r:=jsonb_build_object('id',coalesce(old->>'id',raw->>'id')::uuid,'shop',s,'code',upper(left(btrim(raw->>'code'),100)),'name',left(btrim(raw->>'name'),160),'category',raw->>'category','spec',left(coalesce(raw->>'spec',''),200),'package',left(coalesce(raw->>'package',''),60),'aliases',left(coalesce(raw->>'aliases',''),250),'compat',left(coalesce(raw->>'compat',''),300),'condition',raw->>'condition','unit',u,'location',loc,'min',mn,'qty',q,'counted',counted,'cost',cost,'notes',left(coalesce(raw->>'notes',''),600),'supplier',left(coalesce(raw->>'supplier',''),120),'archived',false);
 return r;
end $$;
-- Small-team workflow: serialize mutations, validate and journal everything in one transaction.
create function stock_private.apply(a jsonb,p_user uuid,who text,agent boolean) returns jsonb
language plpgsql set search_path='' as $$
declare k text:=a->>'kind'; op uuid:=(a->>'op')::uuid; op2 uuid; i jsonb; j jsonb; old jsonb; s text; t text; n numeric; d numeric; p text; c integer; z integer; prev stock_private.operations%rowtype; note text; os text;
begin
 if op is null then raise exception 'Identificador de operação obrigatório'; end if;
 if agent is not true and p_user is null then raise exception 'Autenticação obrigatória'; end if;
 perform pg_advisory_xact_lock(8031701);
 select * into prev from stock_private.operations where id=op;
 if found then
   if prev.payload=a and prev.actor=who then return jsonb_build_object('ok',true,'repeated',true); end if;
   raise exception 'Identificador já utilizado';
 end if;
 note:=coalesce(a->>'note',''); os:=coalesce(a->>'os','');
 if k='locations' then
   s:=a->>'shop'; if not stock_private.allowed(p_user,s,true,agent) then raise exception 'Sem permissão'; end if;
   p:=upper(btrim(a->>'prefix')); c:=(a->>'total')::integer;
   if p is null or p !~ '^[A-Z0-9-]{1,20}$' or c is null or c not between 1 and 300 then raise exception 'Gaveteiro inválido'; end if;
   for z in 1..c loop insert into stock_private.locations values(s,p||'-'||case when z<10 then '0'||z::text else z::text end,'Gaveta '||p||'-'||case when z<10 then '0'||z::text else z::text end) on conflict do nothing; end loop;
 elsif k='add' then
   s:=upper(a->'item'->>'shop'); if not stock_private.allowed(p_user,s,true,agent) then raise exception 'Sem permissão'; end if;
   i:=stock_private.clean_item(a->'item');
   insert into stock_private.items values((i->>'id')::uuid,s,i);
   perform stock_private.write_move(i,case when (i->>'counted')::boolean then 'Inventário inicial' else 'Cadastro pendente' end,(i->>'qty')::numeric,'Cadastro inicial','',who,op);
 elsif k in ('edit','move','archive','transfer') then
   select doc into i from stock_private.items where id=coalesce(a->>'id',a->'item'->>'id')::uuid and not (doc->>'archived')::boolean;
   if i is null then raise exception 'Ficha não encontrada'; end if;
   s:=i->>'shop';
   if not stock_private.allowed(p_user,s,k in ('edit','archive') or (k='move' and a->>'type'='Contagem'),agent) then raise exception 'Sem permissão'; end if;
   if k='edit' then
     old:=i; i:=stock_private.clean_item(a->'item',old);
     update stock_private.items set doc=i where id=(i->>'id')::uuid;
     perform stock_private.write_move(i,'Edição de ficha',0,'Ficha atualizada','',who,op,jsonb_build_object('before',old,'after',i));
   elsif k='archive' then
     if (i->>'qty')::numeric<>0 then raise exception 'A ficha precisa estar zerada'; end if;
     i:=i||jsonb_build_object('archived',true);
     update stock_private.items set doc=i where id=(i->>'id')::uuid;
     perform stock_private.write_move(i,'Arquivamento',0,'Ficha arquivada','',who,op);
   elsif k='move' then
     t:=a->>'type';
     if t is null or t not in ('Entrada','Retirada','Devolução','Perda','Contagem') then raise exception 'Movimentação inválida'; end if;
     n:=stock_private.quantity(a->>'qty',i->>'unit',t='Contagem');
     if t='Contagem' then
       if (a->>'expected')::numeric is distinct from (i->>'qty')::numeric or (a->>'expected_counted')::boolean is distinct from (i->>'counted')::boolean then raise exception 'Saldo mudou. Reabra a contagem'; end if;
       if btrim(note)='' then raise exception 'Informe o motivo da contagem'; end if;
       d:=n-(i->>'qty')::numeric; i:=i||jsonb_build_object('counted',true);
     else
       if not (i->>'counted')::boolean then raise exception 'Faça a contagem inicial'; end if;
       if t='Perda' and btrim(note)='' then raise exception 'Informe o motivo da perda'; end if;
       d:=case when t in ('Retirada','Perda') then -n else n end;
     end if;
     if (i->>'qty')::numeric+d<0 then raise exception 'Saldo insuficiente'; end if;
     i:=i||jsonb_build_object('qty',(i->>'qty')::numeric+d);
     update stock_private.items set doc=i where id=(i->>'id')::uuid;
     perform stock_private.write_move(i,t,d,note,os,who,op);
   else
     op2:=(a->>'op2')::uuid;
     select doc into j from stock_private.items where id=(a->>'dest')::uuid and not (doc->>'archived')::boolean;
     if j is null or i->>'id'=j->>'id' or not (i->>'counted')::boolean or not (j->>'counted')::boolean then raise exception 'Selecione dois saldos conferidos'; end if;
     if not stock_private.allowed(p_user,j->>'shop',false,agent) then raise exception 'Sem acesso à loja de destino'; end if;
     if lower(i->>'code')<>lower(j->>'code') or i->>'unit'<>j->>'unit' or i->>'condition'<>j->>'condition' then raise exception 'Destino incompatível'; end if;
     n:=stock_private.quantity(a->>'qty',i->>'unit',false);
     if (i->>'qty')::numeric<n then raise exception 'Saldo insuficiente'; end if;
     i:=i||jsonb_build_object('qty',(i->>'qty')::numeric-n);
     j:=j||jsonb_build_object('qty',(j->>'qty')::numeric+n);
     update stock_private.items set doc=i where id=(i->>'id')::uuid;
     update stock_private.items set doc=j where id=(j->>'id')::uuid;
     perform stock_private.write_move(i,'Transferência saída',-n,'Destino: '||(j->>'shop')||' / '||(j->>'location'),os,who,op,jsonb_build_object('transfer',op));
     perform stock_private.write_move(j,'Transferência entrada',n,'Origem: '||(i->>'shop')||' / '||(i->>'location'),os,who,op2,jsonb_build_object('transfer',op));
   end if;
 else raise exception 'Operação inválida'; end if;
 insert into stock_private.operations(id,payload,actor) values(op,a,who);
 return jsonb_build_object('ok',true);
end $$;
create function public.stock_apply(a jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); who text;
begin
 if u is null then raise exception 'Autenticação obrigatória'; end if;
 who:=coalesce(auth.jwt()->>'email',u::text)||' ['||u::text||']';
 return stock_private.apply(a,u,who,false);
end $$;
create function public.stock_snapshot() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('version',1,
 'shops',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'role',m.role) order by s.id) from stock_private.memberships m join stock_private.shops s on s.id=m.shop where m.user_id=auth.uid()),'[]'::jsonb),
 'locations',coalesce((select jsonb_agg(to_jsonb(l) order by l.shop,l.code) from stock_private.locations l where stock_private.allowed(auth.uid(),l.shop,false,false)),'[]'::jsonb),
 'items',coalesce((select jsonb_agg(i.doc order by i.doc->>'code') from stock_private.items i where stock_private.allowed(auth.uid(),i.shop,false,false)),'[]'::jsonb),
 'moves',coalesce((select jsonb_agg(m.doc order by m.at desc) from stock_private.moves m where stock_private.allowed(auth.uid(),m.shop,false,false)),'[]'::jsonb));
$$;
-- ADMINISTRATIVE SQL ONLY: execute via authorized Supabase SQL editor / connector.
-- Never grant to browser roles. Always use this procedure rather than UPDATE on stock tables.
create function stock_private.agent_apply(a jsonb,reason text) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if coalesce(btrim(reason),'')='' then raise exception 'Motivo administrativo obrigatório'; end if;
 return stock_private.apply(a,null,'ChatGPT / administração: '||left(reason,75),true);
end $$;
revoke execute on all functions in schema stock_private from public, anon, authenticated;
revoke execute on function public.stock_apply(jsonb) from public, anon, authenticated;
revoke execute on function public.stock_snapshot() from public, anon, authenticated;
grant execute on function public.stock_apply(jsonb) to authenticated;
grant execute on function public.stock_snapshot() to authenticated;
commit;
