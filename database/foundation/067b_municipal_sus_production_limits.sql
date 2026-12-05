-- 067B: validação de produção APAC/AIH regulada, sem emissão ou faturamento.
-- Decisão externa mais recente conhecida na data da execução; empates rejeitados.
create function lc_private.guard_municipal_sus_production() returns trigger language plpgsql security invoker set search_path='' as $$
declare r lc_private.sus_authorization_requests%rowtype; d lc_private.sus_authorization_decisions%rowtype; lim bigint; used bigint; n int;
begin
 if TG_OP='UPDATE' then
  if exists(select 1 from lc_private.municipal_sus_authorization_links l where l.sus_request_id=old.request_id) then raise exception 'regulated SUS production immutable' using errcode='23514'; end if;
 elsif TG_OP='DELETE' then
  if exists(select 1 from lc_private.municipal_sus_authorization_links l where l.sus_request_id=old.request_id) then raise exception 'regulated SUS production immutable' using errcode='23514'; end if;
  return old;
 end if;
 if new.instrument not in ('APAC','AIH') or not exists(select 1 from lc_private.municipal_sus_authorization_links l where l.sus_request_id=new.request_id) then return new; end if;
 select * into r from lc_private.sus_authorization_requests where id=new.request_id for update;
 if r.id is null or new.performed_on is null then raise exception 'missing regulated SUS request or execution date' using errcode='23514';end if;
 select * into d from lc_private.sus_authorization_decisions x where x.request_id=r.id and (x.decided_at at time zone 'America/Sao_Paulo')::date<=new.performed_on order by x.decided_at desc limit 1;
 if d.id is null or d.decision<>'approved' or new.performed_on not between d.valid_from and d.valid_until then raise exception 'no effective SUS authorization on execution date' using errcode='23514';end if;
 select count(*) into n from lc_private.sus_authorization_decisions x where x.request_id=r.id and x.decided_at=d.decided_at;
 if n<>1 then raise exception 'ambiguous SUS decision chronology' using errcode='23514';end if;
 select coalesce(sum(ai.authorized_quantity),0) into lim from lc_private.sus_authorized_items ai join lc_private.municipal_sus_authorization_item_links l on l.sus_item_id=ai.item_id and l.sus_request_id=ai.request_id and l.company_id=ai.company_id where ai.decision_id=d.id and ai.competence=new.competence and ai.procedure_code=new.procedure_code;
 select coalesce(sum(x.quantity),0) into used from lc_private.sus_production x where x.request_id=r.id and x.competence=new.competence and x.procedure_code=new.procedure_code and x.id<>new.id;
 if used+new.quantity>lim then raise exception 'regulated SUS production exceeds authorized quantity' using errcode='23514';end if;
 return new;
end $$;
revoke all on function lc_private.guard_municipal_sus_production() from public,anon,authenticated,service_role;
create trigger municipal_sus_production_guard before insert or update or delete on lc_private.sus_production for each row execute function lc_private.guard_municipal_sus_production();
create index municipal_sus_production_request_qty_idx on lc_private.sus_production(request_id,competence,procedure_code) where request_id is not null;
