-- GoTrue persists app_metadata and confirmation in subsequent updates.
-- Bind only trusted metadata; Auth rows without a membership cannot use the stock API.
create or replace function stock_private.redeem_invite() returns trigger language plpgsql security definer set search_path='' as $$
declare h text; n int;
begin
 h:=new.raw_app_meta_data->>'stock_invite_hash';
 if h is null then return new; end if;
 if exists(select 1 from stock_private.team where user_id=new.id and email=lower(new.email)) then return new; end if;
 perform set_config('stock.actor_name','Cadastro por convite',true);
 perform set_config('stock.source','invite',true);
 perform set_config('stock.actor_id',new.id::text,true);
 update stock_private.team set user_id=new.id, invite_hash=null, invite_expires=null
 where invite_hash=h and active and user_id is null and invite_expires>now() and email=lower(new.email);
 get diagnostics n=row_count;
 if n<>1 then raise exception 'Convite inválido ou expirado'; end if;
 return new;
end $$;
create trigger stock_redeem_invite_update after update of raw_app_meta_data on auth.users for each row execute function stock_private.redeem_invite();
revoke all on function stock_private.redeem_invite() from public,anon,authenticated,service_role;
