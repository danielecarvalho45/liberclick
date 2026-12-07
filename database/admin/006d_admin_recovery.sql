-- Admin 06d: resgate programado por entrada, sem impor prazo universal.
create function lc_private.admin_recovery_schedule(p_company uuid,p_branch uuid,p_entry uuid,p_due timestamptz,p_reason text) returns void language plpgsql security definer set search_path='' as $$
declare e public.queue_entries%rowtype;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if p_due is null or not isfinite(p_due) or p_due<=statement_timestamp() or nullif(btrim(p_reason),'') is null then raise exception 'Prazo ou justificativa inválidos' using errcode='22023'; end if;
 select v.* into e from public.queue_entries v join public.service_queues q on (q.company_id,q.branch_id,q.id)=(v.company_id,v.branch_id,v.queue_id) where v.company_id=p_company and v.branch_id=p_branch and v.id=p_entry and v.status in ('waiting','in_progress') and q.active and q.queue_type='no_response';
 if not found then raise exception 'Entrada indisponível' using errcode='42501'; end if;
 if exists(select 1 from public.service_offers where company_id=p_company and branch_id=p_branch and entry_id=e.id and (status='pending' or (status='accepted' and appointment_id is null))) then raise exception 'Oferta em andamento' using errcode='23514'; end if;
 update public.queue_entries set next_action_at=p_due where id=e.id;
 insert into public.queue_events(company_id,branch_id,entry_id,actor_id,event_code,reason) values(p_company,p_branch,e.id,auth.uid(),'admin.recovery_scheduled',btrim(p_reason));
end $$;
revoke all on function lc_private.admin_recovery_schedule(uuid,uuid,uuid,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_recovery_schedule(uuid,uuid,uuid,timestamptz,text) to authenticated;
create function public.admin_recovery_schedule(p_company uuid,p_branch uuid,p_entry uuid,p_due timestamptz,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_recovery_schedule(p_company,p_branch,p_entry,p_due,p_reason) $$;
revoke all on function public.admin_recovery_schedule(uuid,uuid,uuid,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_recovery_schedule(uuid,uuid,uuid,timestamptz,text) to authenticated;
create function lc_private.admin_recovery_tick() returns integer language plpgsql security invoker set search_path='' as $$
declare x record; e public.queue_entries%rowtype; q public.service_queues%rowtype; target uuid; dest uuid; n integer:=0;
begin
 for x in select v.id,v.company_id from public.queue_entries v where v.status in ('waiting','in_progress') and v.next_action_at<=statement_timestamp() and exists(select 1 from public.queue_events h where h.company_id=v.company_id and h.branch_id=v.branch_id and h.entry_id=v.id and h.event_code='admin.recovery_scheduled') order by v.company_id,v.id loop
 perform 1 from public.companies where id=x.company_id for update;
 select * into e from public.queue_entries where id=x.id and status in ('waiting','in_progress') and next_action_at<=statement_timestamp() for update;
 if not found then continue; end if;
 if not lc_private.module_is_entitled(e.company_id,e.branch_id,'admin') or not lc_private.module_is_entitled(e.company_id,e.branch_id,'scheduling') then continue; end if;
 select * into q from public.service_queues where company_id=e.company_id and branch_id=e.branch_id and id=e.queue_id and active and queue_type='no_response';
 if not found then continue; end if;
 if exists(select 1 from public.service_offers where company_id=e.company_id and branch_id=e.branch_id and entry_id=e.id and (status='pending' or (status='accepted' and appointment_id is null))) then continue; end if;
 if not exists(select 1 from public.customer_branches b join public.customers c on (c.company_id,c.id)=(b.company_id,b.customer_id) where b.company_id=e.company_id and b.branch_id=e.branch_id and b.customer_id=e.customer_id and b.active and c.active) then continue; end if;
 if q.service_id is not null and not exists(select 1 from public.branch_services b join public.services s on (s.company_id,s.id)=(b.company_id,b.service_id) where b.company_id=e.company_id and b.branch_id=e.branch_id and b.service_id=q.service_id and b.active and s.active) then continue; end if;
 select case when count(*)=1 then (array_agg(id))[1] else null end into target from public.service_queues where company_id=e.company_id and branch_id=e.branch_id and active and queue_type='recovery' and service_id is not distinct from q.service_id;
 if target is null or exists(select 1 from public.queue_entries where company_id=e.company_id and branch_id=e.branch_id and queue_id=target and customer_id=e.customer_id and status in ('waiting','in_progress')) then continue; end if;
 insert into public.queue_entries(company_id,branch_id,queue_id,customer_id,priority) values(e.company_id,e.branch_id,target,e.customer_id,e.priority) returning id into dest;
 update public.queue_entries set status='transferred',closed_at=statement_timestamp(),next_action_at=null where id=e.id;
 insert into public.queue_events(company_id,branch_id,entry_id,event_code,reason) values(e.company_id,e.branch_id,e.id,'transferred','Resgate programado: '||dest::text),(e.company_id,e.branch_id,dest,'received_transfer','Origem: '||e.id::text);
 n:=n+1;
 end loop;
 return n;
end $$;
revoke all on function lc_private.admin_recovery_tick() from public,anon,authenticated,service_role;
select cron.schedule('liberclick_admin_recovery_30min','*/30 * * * *','select lc_private.admin_recovery_tick()');
