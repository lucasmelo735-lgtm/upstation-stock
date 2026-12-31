-- UPStation Stock 0.2.0: apply AFTER 001_stock.sql, once.
begin;
create table stock_private.technicians(
 id uuid primary key, shop text not null references stock_private.shops(id), name text not null check(length(btrim(name)) between 1 and 80), active boolean not null default true
);
create unique index stock_tech_unique on stock_private.technicians(shop,lower(btrim(name)));
alter table stock_private.technicians enable row level security;
revoke all on stock_private.technicians from public,anon,authenticated;
-- Keep prior validated operations, add a photo field without changing older records.
alter function stock_private.clean_item(jsonb,jsonb) rename to clean_item_v1;
create function stock_private.clean_item(raw jsonb,old jsonb default null) returns jsonb
language plpgsql set search_path='' as $$
declare r jsonb; p text:=coalesce(raw->>'photo',old->>'photo','');
begin
 if length(p)>120000 or (p<>'' and p !~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$') then raise exception 'Foto inválida'; end if;
 r:=stock_private.clean_item_v1(raw,old);
 return r||jsonb_build_object('photo',p);
end $$;
alter function stock_private.apply(jsonb,uuid,text,boolean) rename to apply_v1;
create function stock_private.apply(a jsonb,p_user uuid,who text,agent boolean) returns jsonb
language plpgsql set search_path='' as $$
declare k text:=a->>'kind'; op uuid:=(a->>'op')::uuid; s text; t stock_private.technicians%rowtype; p jsonb; i jsonb; j jsonb; line_op uuid; ids uuid[]:='{}'; ops uuid[]:='{}'; prev stock_private.operations%rowtype; n text; os text; note text; internal boolean; line_id uuid;
begin
 if k not in ('withdraw_batch','technician') then
   if k='move' and a->>'type'='Retirada' and agent is not true then raise exception 'Registre a retirada pelo catálogo, selecionando um técnico'; end if;
   if k in ('add','edit') then
     -- Validate photo even if an old cached plan calls the legacy cleaner.
     n:=coalesce(a->'item'->>'photo','');
     if length(n)>120000 or (n<>'' and n !~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$') then raise exception 'Foto inválida'; end if;
     j:=stock_private.apply_v1(a,p_user,who,agent);
     if (a->'item') ? 'photo' and not coalesce((j->>'repeated')::boolean,false) then
       update stock_private.items set doc=doc||jsonb_build_object('photo',n) where id=(a->'item'->>'id')::uuid;
     end if;
     return j;
   end if;
   return stock_private.apply_v1(a,p_user,who,agent);
 end if;
 if op is null or (agent is not true and p_user is null) then raise exception 'Operação ou autenticação inválida'; end if;
 perform pg_advisory_xact_lock(8031701);
 select * into prev from stock_private.operations where id=op;
 if found then
   if prev.payload=a and prev.actor=who then return jsonb_build_object('ok',true,'repeated',true); end if;
   raise exception 'Identificador já utilizado';
 end if;
 if k='technician' then
   p:=a->'technician';s:=p->>'shop';n:=left(btrim(p->>'name'),80);
   if not stock_private.allowed(p_user,s,true,agent) or coalesce(n,'')='' then raise exception 'Informe o nome e uma loja autorizada'; end if;
   select * into t from stock_private.technicians where id=(p->>'id')::uuid;
   if found and t.shop<>s then raise exception 'Não altere a loja do técnico'; end if;
   insert into stock_private.technicians(id,shop,name,active) values((p->>'id')::uuid,s,n,coalesce((p->>'active')::boolean,true))
   on conflict(id) do update set name=excluded.name,active=excluded.active;
 else
   s:=a->>'shop'; if not stock_private.allowed(p_user,s,false,agent) then raise exception 'Sem permissão'; end if;
   select * into t from stock_private.technicians where id=(a->>'technician_id')::uuid and shop=s and active;
   if not found then raise exception 'Selecione um técnico ativo'; end if;
   os:=left(btrim(coalesce(a->>'os','')),80); note:=left(btrim(coalesce(a->>'note','')),600); internal:=coalesce((a->>'internal')::boolean,false);
   if os='' and not internal then raise exception 'Informe a OS ou marque uso interno'; end if;
   if internal and note='' then raise exception 'Informe o motivo do uso interno'; end if;
   if coalesce(jsonb_typeof(a->'lines'),'')<>'array' then raise exception 'Itens inválidos'; end if;
   if jsonb_array_length(a->'lines') not between 1 and 50 then raise exception 'Selecione entre 1 e 50 fichas'; end if;
   for p in select value from jsonb_array_elements(a->'lines') loop
      line_id:=(p->>'id')::uuid;line_op:=(p->>'op')::uuid;
      if line_id is null or line_op is null or line_op=op or line_id=any(ids) or line_op=any(ops) or exists(select 1 from stock_private.operations where id=line_op) then raise exception 'Itens ou identificadores duplicados'; end if;
      ids:=array_append(ids,line_id);ops:=array_append(ops,line_op);
      select doc into i from stock_private.items where id=line_id and shop=s and not (doc->>'archived')::boolean;
      if i is null then raise exception 'Ficha indisponível'; end if;
      perform stock_private.apply_v1(jsonb_build_object('kind','move','op',line_op,'id',line_id,'type','Retirada','qty',p->>'qty','os',os,'note',note),p_user,who,agent);
      update stock_private.moves set doc=doc||jsonb_build_object('actor',t.name,'operator',who,'technician_id',t.id,'batch_id',op,'internal',internal) where id=line_op;
   end loop;
 end if;
 insert into stock_private.operations(id,payload,actor) values(op,a,who);
 return jsonb_build_object('ok',true);
end $$;
-- Explicitly rebind public/agent entry points after renaming prior function.
create or replace function public.stock_apply(a jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); who text;
begin
 if u is null then raise exception 'Autenticação obrigatória'; end if;
 who:=coalesce(auth.jwt()->>'email',u::text)||' ['||u::text||']';
 return stock_private.apply(a,u,who,false);
end $$;
create or replace function stock_private.agent_apply(a jsonb,reason text) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if coalesce(btrim(reason),'')='' then raise exception 'Motivo administrativo obrigatório'; end if;
 return stock_private.apply(a,null,'ChatGPT / administração: '||left(reason,75),true);
end $$;
create or replace function public.stock_snapshot() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('version',1,'features',jsonb_build_array('catalog-v2','withdraw-batch'),
 'shops',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'role',m.role) order by s.id) from stock_private.memberships m join stock_private.shops s on s.id=m.shop where m.user_id=auth.uid()),'[]'::jsonb),
 'locations',coalesce((select jsonb_agg(to_jsonb(l) order by l.shop,l.code) from stock_private.locations l where stock_private.allowed(auth.uid(),l.shop,false,false)),'[]'::jsonb),
 'items',coalesce((select jsonb_agg(i.doc order by i.doc->>'code') from stock_private.items i where stock_private.allowed(auth.uid(),i.shop,false,false)),'[]'::jsonb),
 'moves',coalesce((select jsonb_agg(m.doc order by m.at desc) from stock_private.moves m where stock_private.allowed(auth.uid(),m.shop,false,false)),'[]'::jsonb),
 'technicians',coalesce((select jsonb_agg(to_jsonb(t) order by t.name) from stock_private.technicians t where stock_private.allowed(auth.uid(),t.shop,false,false)),'[]'::jsonb));
$$;
revoke execute on all functions in schema stock_private from public,anon,authenticated;
revoke execute on function public.stock_apply(jsonb) from public,anon,authenticated;
revoke execute on function public.stock_snapshot() from public,anon,authenticated;
grant execute on function public.stock_apply(jsonb) to authenticated;
grant execute on function public.stock_snapshot() to authenticated;
commit;
