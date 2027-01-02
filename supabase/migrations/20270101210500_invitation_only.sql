create or replace function stock_private.redeem_invite() returns trigger language plpgsql security definer set search_path='' as $$
declare h text; n int;
begin
 h:=new.raw_app_meta_data->>'stock_invite_hash';
 if h is null or new.email_confirmed_at is null then raise exception 'Cadastro somente por convite'; end if;
 perform set_config('stock.actor_name','Cadastro por convite',true);
 perform set_config('stock.source','invite',true);
 perform set_config('stock.actor_id',new.id::text,true);
 update stock_private.team set user_id=new.id, invite_hash=null, invite_expires=null
 where invite_hash=h and active and user_id is null and invite_expires>now() and email=lower(new.email);
 get diagnostics n=row_count;
 if n<>1 then raise exception 'Convite inválido ou expirado'; end if;
 return new;
end $$;
revoke all on function stock_private.redeem_invite() from public,anon,authenticated,service_role;
