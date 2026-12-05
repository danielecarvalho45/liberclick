-- 067C: preserve the sources of regulated production and serialize authorization writes.
create function lc_private.guard_municipal_sus_source_history() returns trigger language plpgsql security invoker set search_path='' as $$
declare rid uuid; oldrid uuid; linked boolean; used boolean;
begin
 if TG_TABLE_NAME='sus_authorization_requests' then
  rid:=old.id;
  if exists(select 1 from lc_private.municipal_sus_authorization_links l where l.sus_request_id=rid) then raise exception 'regulated SUS request immutable' using errcode='23514';end if;
  if TG_OP='DELETE' then return old;else return new;end if;
 end if;
 if TG_OP<>'INSERT' then oldrid:=old.request_id; end if;
 if TG_OP<>'DELETE' then rid:=new.request_id; else rid:=oldrid; end if;
 perform 1 from lc_private.sus_authorization_requests r where r.id in (rid,oldrid) order by r.id for update;
 select exists(select 1 from lc_private.municipal_sus_authorization_links l where l.sus_request_id in (rid,oldrid)) into linked;
 select exists(select 1 from lc_private.sus_production p where p.request_id in (rid,oldrid)) into used;
 if linked and TG_OP<>'INSERT' then raise exception 'regulated SUS authorization evidence immutable' using errcode='23514';end if;
 if linked and used and TG_OP='INSERT' then
  if TG_TABLE_NAME='sus_authorized_items' or TG_TABLE_NAME='sus_authorization_items' then
   raise exception 'regulated SUS item evidence frozen after production' using errcode='23514';
  elsif TG_TABLE_NAME='sus_authorization_decisions' and exists(select 1 from lc_private.sus_production p where p.request_id=rid and p.performed_on >= (new.decided_at at time zone 'America/Sao_Paulo')::date) then
   raise exception 'retroactive decision requires historical reconciliation' using errcode='23514';
  end if;
 end if;
 if TG_OP='DELETE' then return old; else return new; end if;
end $$;
revoke all on function lc_private.guard_municipal_sus_source_history() from public,anon,authenticated,service_role;
create trigger municipal_sus_source_history before update or delete on lc_private.sus_authorization_requests for each row execute function lc_private.guard_municipal_sus_source_history();
create trigger municipal_sus_source_history before insert or update or delete on lc_private.sus_authorization_decisions for each row execute function lc_private.guard_municipal_sus_source_history();
create trigger municipal_sus_source_history before insert or update or delete on lc_private.sus_authorization_items for each row execute function lc_private.guard_municipal_sus_source_history();
create trigger municipal_sus_source_history before insert or update or delete on lc_private.sus_authorized_items for each row execute function lc_private.guard_municipal_sus_source_history();
create function lc_private.guard_municipal_sus_link_after_production() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 perform 1 from lc_private.sus_authorization_requests r where r.id=new.sus_request_id for update;
 if exists(select 1 from lc_private.sus_production p where p.request_id=new.sus_request_id) then raise exception 'existing production requires reconciliation before municipal linkage' using errcode='23514';end if;
 return new;
end $$;
revoke all on function lc_private.guard_municipal_sus_link_after_production() from public,anon,authenticated,service_role;
create trigger municipal_sus_link_after_production before insert on lc_private.municipal_sus_authorization_links for each row execute function lc_private.guard_municipal_sus_link_after_production();
-- Lock even currently unlinked APAC/AIH production to coordinate with linkage.
create function lc_private.lock_sus_production_request() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if TG_OP='INSERT' then perform 1 from lc_private.sus_authorization_requests where id=new.request_id for update;return new;
 elsif TG_OP='DELETE' then perform 1 from lc_private.sus_authorization_requests where id=old.request_id for update;return old;
 else perform 1 from lc_private.sus_authorization_requests where id in (old.request_id,new.request_id) order by id for update;return new;end if;
end $$;
revoke all on function lc_private.lock_sus_production_request() from public,anon,authenticated,service_role;
create trigger a_municipal_sus_production_lock before insert or update or delete on lc_private.sus_production for each row execute function lc_private.lock_sus_production_request();