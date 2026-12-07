-- Admin 06c: expiração automática e transferência para fila de sem resposta explicitamente configurada.
create function lc_private.admin_offer_expire_tick() returns integer language plpgsql security invoker set search_path='' as $$
declare x record; o public.service_offers%rowtype; e public.queue_entries%rowtype; q public.service_queues%rowtype; target uuid; n integer:=0; new_entry uuid;
begin
 for x in select a.id,a.company_id from public.service_offers a where a.status='pending' and a.expires_at<=statement_timestamp()
 and exists(select 1 from public.queue_events v where v.company_id=a.company_id and v.branch_id=a.branch_id and v.entry_id=a.entry_id and v.event_code='offer_created' and v.reason=a.id::text)
 order by a.company_id,a.id loop
 perform 1 from public.companies where id=x.company_id for update;
 select * into o from public.service_offers where id=x.id and status='pending' and expires_at<=statement_timestamp() for update;
 if not found then continue; end if;
 if not lc_private.module_is_entitled(o.company_id,o.branch_id,'admin') or not lc_private.module_is_entitled(o.company_id,o.branch_id,'scheduling') then continue; end if;
 select * into e from public.queue_entries where company_id=o.company_id and branch_id=o.branch_id and id=o.entry_id and status in ('waiting','in_progress') for update;
 if not found then continue; end if;
 select * into q from public.service_queues where company_id=o.company_id and branch_id=o.branch_id and id=e.queue_id;
 update public.service_offers set status='no_response' where id=o.id;
 update public.queue_entries set next_action_at=null where id=e.id;
 insert into public.queue_events(company_id,branch_id,entry_id,event_code,reason) values(o.company_id,o.branch_id,e.id,'offer_no_response','Prazo expirado: '||o.id::text);
 -- Só transferir quando existir exatamente uma fila compatível, sem presumir prazos de resgate.
 select case when count(*)=1 then (array_agg(id))[1] else null end into target from public.service_queues where company_id=o.company_id and branch_id=o.branch_id and active and queue_type='no_response' and service_id is not distinct from q.service_id and id<>q.id;
 if target is not null and not exists(select 1 from public.queue_entries where company_id=o.company_id and branch_id=o.branch_id and queue_id=target and customer_id=o.customer_id and status in ('waiting','in_progress'))
 and exists(select 1 from public.customer_branches b join public.customers c on (c.company_id,c.id)=(b.company_id,b.customer_id) where b.company_id=o.company_id and b.branch_id=o.branch_id and b.customer_id=o.customer_id and b.active and c.active)
 and not exists(select 1 from public.service_offers where company_id=o.company_id and branch_id=o.branch_id and entry_id=e.id and (status='pending' or (status='accepted' and appointment_id is null)))
 then
 insert into public.queue_entries(company_id,branch_id,queue_id,customer_id,priority) values(o.company_id,o.branch_id,target,o.customer_id,e.priority) returning id into new_entry;
 update public.queue_entries set status='transferred',closed_at=statement_timestamp() where id=e.id;
 insert into public.queue_events(company_id,branch_id,entry_id,event_code,reason) values(o.company_id,o.branch_id,e.id,'transferred','Sem resposta; destino: '||new_entry::text),(o.company_id,o.branch_id,new_entry,'received_transfer','Origem: '||e.id::text);
 end if;
 n:=n+1;
 end loop;
 return n;
end $$;
revoke all on function lc_private.admin_offer_expire_tick() from public,anon,authenticated,service_role;
select cron.schedule('liberclick_admin_offer_expiry_30min','*/30 * * * *','select lc_private.admin_offer_expire_tick()');
