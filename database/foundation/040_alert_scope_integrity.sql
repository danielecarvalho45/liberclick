create or replace function lc_private.enforce_alert_scope() returns trigger language plpgsql security invoker set search_path='' as $$
declare e public.platform_access_events%rowtype; i public.security_incidents%rowtype;
begin
 select * into strict e from public.platform_access_events where id=new.access_event_id for share;
 if new.incident_id is not null then
 select * into strict i from public.security_incidents where id=new.incident_id for share;
 if e.company_id is distinct from i.company_id or e.branch_id is distinct from i.branch_id then raise exception 'Alert and incident scope mismatch' using errcode='23514'; end if;
 end if;
 return new;
end $$;
create function lc_private.protect_alert_event_scope() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.company_id,new.branch_id) is distinct from (old.company_id,old.branch_id) and exists(select 1 from public.security_alerts where access_event_id=old.id) then raise exception 'Alert event scope locked' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_alert_event_scope before update of company_id,branch_id on public.platform_access_events for each row execute function lc_private.protect_alert_event_scope();
create function lc_private.protect_alert_incident_scope() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.company_id,new.branch_id) is distinct from (old.company_id,old.branch_id) and exists(select 1 from public.security_alerts where incident_id=old.id) then raise exception 'Alert incident scope locked' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_alert_incident_scope before update of company_id,branch_id on public.security_incidents for each row execute function lc_private.protect_alert_incident_scope();
revoke all on function lc_private.enforce_alert_scope(),lc_private.protect_alert_event_scope(),lc_private.protect_alert_incident_scope() from public,anon,authenticated,service_role;
