-- UPStation Stock 0.3.0. Apply once, AFTER 001 and 003.
begin;
alter table stock_private.memberships add column active boolean not null default true;
alter table stock_private.memberships add column display_name text not null default '';
alter table stock_private.locations add column rack text;
alter table stock_private.locations add column position integer;
alter table stock_private.locations add column layout text not null default 'grid' check(layout in ('grid','fasterr38'));
alter table stock_private.locations add column total integer;
create or replace function stock_private.allowed(p_user uuid,p_shop text,p_admin boolean,p_agent boolean) returns boolean
language sql stable set search_path='' as $$
 select exists(select 1 from stock_private.shops s where s.id=p_shop)
 and (p_agent or exists(select 1 from stock_private.memberships m where m.user_id=p_user and m.shop=p_shop and m.active and (not p_admin or m.role='admin')));
$$;
alter function stock_private.apply(jsonb,uuid,text,boolean) rename to apply_v2;
create function stock_private.apply(a jsonb,p_user uuid,who text,agent boolean) returns jsonb
language plpgsql set search_path='' as $$
declare
 k text:=a->>'kind'; op uuid:=(a->>'op')::uuid; s text; i jsonb; j jsonb;
 p jsonb; target uuid; mail text; nm text; rl text; enabled boolean; prefix text; total integer; layout text; z integer; c text;
 prev stock_private.operations%rowtype; n numeric; outstanding numeric; os text; note text; internal boolean; actor_name text; delta numeric; t text; uid_text text:=p_user::text;
begin
 if op is null or (agent is not true and p_user is null) then raise exception 'Autenticação ou operação inválida'; end if;
 perform pg_advisory_xact_lock(8031701);
 -- Resolve the target shop and authorize BEFORE idempotent success or mutation.
 if k='edit' and (a->>'id') is not null and (a->>'id') is distinct from (a->'item'->>'id') then raise exception 'Identificadores divergentes'; end if;
 if k in ('withdraw_direct','return_direct','edit','move','archive','transfer') then
   select doc into i from stock_private.items where id=coalesce(a->>'id',a->'item'->>'id')::uuid;
   if i is null then raise exception 'Ficha indisponível'; end if;
   s:=i->>'shop';
 elsif k='add' then s:=upper(a->'item'->>'shop');
 elsif k='member' then s:=a->'member'->>'shop';
 elsif k='locations' then s:=a->>'shop';
 else raise exception 'Operação inválida nesta versão'; end if;
 if not stock_private.allowed(p_user,s,k not in ('withdraw_direct','return_direct'),agent) then raise exception 'Sem permissão'; end if;
 if k='transfer' then
   select doc into j from stock_private.items where id=(a->>'dest')::uuid;
   if j is null or not stock_private.allowed(p_user,j->>'shop',true,agent) then raise exception 'Sem permissão no destino'; end if;
 end if;
 select * into prev from stock_private.operations where id=op;
 if found then
   if prev.payload=a and prev.actor=who then return jsonb_build_object('ok',true,'repeated',true); end if;
   raise exception 'Identificador já utilizado';
 end if;
 if k in ('withdraw_direct','return_direct') then
   if agent is true then raise exception 'Retirada individual exige usuário autenticado'; end if;
   if (i->>'archived')::boolean or not (i->>'counted')::boolean then raise exception 'Ficha indisponível ou não conferida'; end if;
   os:=left(btrim(coalesce(a->>'os','')),80); note:=left(btrim(coalesce(a->>'note','')),600); internal:=coalesce((a->>'internal')::boolean,false);
   if os='' and not internal then raise exception 'Informe a OS ou marque uso interno'; end if;
   if internal and note='' then raise exception 'Informe o motivo do uso interno'; end if;
   n:=stock_private.quantity(a->>'qty',i->>'unit',false);
   select coalesce(nullif(btrim(m.display_name),''),nullif(auth.jwt()->>'email',''),p_user::text) into actor_name
     from stock_private.memberships m where m.user_id=p_user and m.shop=s and m.active;
   if actor_name is null then raise exception 'Usuário sem acesso'; end if;
   if k='return_direct' then
     select coalesce(sum(-(m.doc->>'delta')::numeric),0) into outstanding from stock_private.moves m where m.item_id=(i->>'id')::uuid and m.doc->>'user_id'=uid_text and coalesce(m.doc->>'os','')=os and coalesce((m.doc->>'internal')::boolean,false)=internal and m.doc->>'type' in ('Retirada','Devolução');
     if n>outstanding then raise exception 'A devolução excede suas retiradas desta OS'; end if;
     delta:=n;t:='Devolução';
   else
     if (i->>'qty')::numeric<n then raise exception 'Saldo insuficiente'; end if;
     delta:=-n;t:='Retirada';
   end if;
   i:=i||jsonb_build_object('qty',(i->>'qty')::numeric+delta);
   update stock_private.items set doc=i where id=(i->>'id')::uuid;
   perform stock_private.write_move(i,t,delta,note,os,actor_name,op);
   update stock_private.moves set doc=doc||jsonb_build_object('user_id',p_user,'operator',who,'internal',internal) where id=op;
 elsif k='member' then
   p:=a->'member';mail:=lower(btrim(p->>'email'));nm:=left(btrim(p->>'name'),80);rl:=p->>'role';enabled:=coalesce((p->>'active')::boolean,true);
   if coalesce(nm,'')='' or rl is null or rl not in ('admin','staff') then raise exception 'Nome ou perfil inválido'; end if;
   select id into target from auth.users where lower(email)=mail;
   if target is null then raise exception 'Conta ainda não existe em Authentication. Convide o usuário primeiro'; end if;
   if p_user=target then raise exception 'Não altere a própria permissão por esta tela'; end if;
   if exists(select 1 from stock_private.memberships m where m.user_id=target and m.shop=s and m.active and m.role='admin') and (not enabled or rl<>'admin') and not exists(select 1 from stock_private.memberships m where m.shop=s and m.user_id<>target and m.active and m.role='admin') then raise exception 'Mantenha um administrador ativo'; end if;
   insert into stock_private.memberships(user_id,shop,role,display_name,active) values(target,s,rl,nm,enabled)
     on conflict(user_id,shop) do update set role=excluded.role,display_name=excluded.display_name,active=excluded.active;
 elsif k='locations' then
   prefix:=upper(btrim(a->>'prefix')); total:=(a->>'total')::integer; layout:=coalesce(a->>'layout','grid');
   if prefix is null or prefix !~ '^[A-Z0-9-]{1,20}$' or total is null or total not between 1 and 300 or layout not in ('grid','fasterr38') or (layout='fasterr38' and total<>38) then raise exception 'Modelo de gaveteiro inválido'; end if;
   for z in 1..total loop
     c:=prefix||'-'||case when z<10 then '0'||z::text else z::text end;
     insert into stock_private.locations(shop,code,name,rack,position,layout,total) values(s,c,'Gaveta '||c,prefix,z,layout,total)
       on conflict(shop,code) do update set rack=excluded.rack,position=excluded.position,layout=excluded.layout,total=excluded.total;
   end loop;
 else
   if k='move' and a->>'type'='Retirada' and agent is not true then raise exception 'Use a retirada direta pelo catálogo'; end if;
   j:=stock_private.apply_v2(a,p_user,who,agent);
   if agent is not true and not coalesce((j->>'repeated')::boolean,false) then
     select coalesce(nullif(btrim(display_name),''),auth.jwt()->>'email',who) into actor_name from stock_private.memberships where user_id=p_user and shop=s and active;
     update stock_private.moves set doc=doc||jsonb_build_object('actor',actor_name,'operator',who,'user_id',p_user) where id=op or (k='transfer' and id=(a->>'op2')::uuid);
   end if;
   return j;
 end if;
 insert into stock_private.operations(id,payload,actor) values(op,a,who);
 return jsonb_build_object('ok',true);
end $$;
create or replace function public.stock_apply(a jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); who text;
begin
 if u is null then raise exception 'Autenticação obrigatória'; end if;
 -- UUID is stable even if an e-mail address changes, and can't be supplied by the client.
 who:='auth:'||u::text;
 return stock_private.apply(a,u,who,false);
end $$;
create or replace function stock_private.agent_apply(a jsonb,reason text) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if coalesce(btrim(reason),'')='' then raise exception 'Motivo administrativo obrigatório'; end if;
 return stock_private.apply(a,null,'ChatGPT / administração: '||left(reason,75),true);
end $$;
create or replace function public.stock_snapshot() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('version',1,'features',jsonb_build_array('catalog-v3','individual-login','drawer-layout'),
 'me',jsonb_build_object('id',auth.uid(),'email',auth.jwt()->>'email','name',coalesce((select nullif(btrim(m.display_name),'') from stock_private.memberships m where m.user_id=auth.uid() and m.active and btrim(m.display_name)<>'' order by m.shop limit 1),auth.jwt()->>'email')),
 'shops',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'role',m.role,'display_name',m.display_name) order by s.id) from stock_private.memberships m join stock_private.shops s on s.id=m.shop where m.user_id=auth.uid() and m.active),'[]'::jsonb),
 'locations',coalesce((select jsonb_agg(to_jsonb(l) order by l.shop,l.code) from stock_private.locations l where stock_private.allowed(auth.uid(),l.shop,false,false)),'[]'::jsonb),
 'items',coalesce((select jsonb_agg(case when stock_private.allowed(auth.uid(),i.shop,true,false) then i.doc else i.doc - array['cost','supplier','notes'] end order by i.doc->>'code') from stock_private.items i where stock_private.allowed(auth.uid(),i.shop,false,false)),'[]'::jsonb),
 'moves',coalesce((select jsonb_agg(m.doc order by m.at desc) from stock_private.moves m where stock_private.allowed(auth.uid(),m.shop,false,false) and (stock_private.allowed(auth.uid(),m.shop,true,false) or m.doc->>'user_id'=auth.uid()::text)),'[]'::jsonb),
 'members',coalesce((select jsonb_agg(jsonb_build_object('id',m.user_id,'email',u.email,'name',m.display_name,'shop',m.shop,'role',m.role,'active',m.active) order by m.display_name,u.email) from stock_private.memberships m join auth.users u on u.id=m.user_id where stock_private.allowed(auth.uid(),m.shop,true,false)),'[]'::jsonb));
$$;
revoke execute on all functions in schema stock_private from public,anon,authenticated;
revoke execute on function public.stock_apply(jsonb) from public,anon,authenticated;
revoke execute on function public.stock_snapshot() from public,anon,authenticated;
grant execute on function public.stock_apply(jsonb) to authenticated;
grant execute on function public.stock_snapshot() to authenticated;
commit;
