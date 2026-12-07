-- Admin 07b: rascunhos de oferta/resgate por identidade de origem; nenhum envio.
alter table public.communications add column admin_offer_id uuid, add column admin_recovery_entry_id uuid;
alter table public.communications add constraint admin_offer_message_fk foreign key(company_id,branch_id,admin_offer_id,customer_id) references public.service_offers(company_id,branch_id,id,customer_id);
alter table public.communications add constraint admin_recovery_message_fk foreign key(company_id,branch_id,admin_recovery_entry_id) references public.queue_entries(company_id,branch_id,id);
alter table public.communications add constraint admin_queue_message_scope check((admin_offer_id is null and admin_recovery_entry_id is null) or (appointment_id is null and regulation_confirmation_id is null and ((admin_offer_id is not null and admin_recovery_entry_id is null and purpose='offer') or (admin_offer_id is null and admin_recovery_entry_id is not null and purpose='recovery'))));
create unique index admin_offer_message_once on public.communications(company_id,branch_id,admin_offer_id) where admin_offer_id is not null;
create unique index admin_recovery_message_once on public.communications(company_id,branch_id,admin_recovery_entry_id) where admin_recovery_entry_id is not null;
create function lc_private.admin_queue_message_tick() returns integer language plpgsql security invoker set search_path='' as $$
declare x record; n integer:=0; k integer; t uuid; ch text;
begin
 for x in
 select o.company_id,o.branch_id,o.customer_id,o.id origin,'offer' purpose from public.service_offers o where o.status='pending' and o.expires_at>clock_timestamp() and exists(select 1 from public.queue_events e where (e.company_id,e.branch_id,e.entry_id)=(o.company_id,o.branch_id,o.entry_id) and e.event_code='offer_created' and e.reason=o.id::text)
 union all
 select e.company_id,e.branch_id,e.customer_id,e.id,'recovery' from public.queue_entries e join public.service_queues q on (q.company_id,q.branch_id,q.id)=(e.company_id,e.branch_id,e.queue_id) where e.status in ('waiting','in_progress') and q.active and q.queue_type='recovery' and exists(select 1 from public.queue_events h join public.queue_events s on s.company_id=h.company_id and s.branch_id=h.branch_id and s.event_code='transferred' and s.reason='Resgate programado: '||e.id::text where (h.company_id,h.branch_id,h.entry_id)=(e.company_id,e.branch_id,e.id) and h.event_code='received_transfer' and h.reason='Origem: '||s.entry_id::text)
 order by 1,2,4
 loop
 perform 1 from public.companies where id=x.company_id for update;
 if not coalesce(lc_private.module_is_entitled(x.company_id,x.branch_id,'admin'),false) or not coalesce(lc_private.module_is_entitled(x.company_id,x.branch_id,'scheduling'),false) then continue; end if;
 if x.purpose='offer' and not exists(select 1 from public.service_offers o join public.queue_entries e on (e.company_id,e.branch_id,e.id)=(o.company_id,o.branch_id,o.entry_id) join public.service_queues q on (q.company_id,q.branch_id,q.id)=(e.company_id,e.branch_id,e.queue_id) join public.branch_services b on (b.company_id,b.branch_id,b.service_id)=(o.company_id,o.branch_id,o.service_id) join public.services s on (s.company_id,s.id)=(b.company_id,b.service_id) where o.id=x.origin and o.status='pending' and o.expires_at>clock_timestamp() and e.status in ('waiting','in_progress') and q.active and b.active and s.active) then continue; end if;
 if x.purpose='recovery' and not exists(select 1 from public.queue_entries e join public.service_queues q on (q.company_id,q.branch_id,q.id)=(e.company_id,e.branch_id,e.queue_id) where e.id=x.origin and e.status in ('waiting','in_progress') and q.active and q.queue_type='recovery' and (q.service_id is null or exists(select 1 from public.branch_services b join public.services s on (s.company_id,s.id)=(b.company_id,b.service_id) where (b.company_id,b.branch_id,b.service_id)=(q.company_id,q.branch_id,q.service_id) and b.active and s.active))) then continue; end if;
 select m.id,m.channel into t,ch from public.message_templates m join public.communication_channels a on (a.company_id,a.branch_id,a.channel)=(m.company_id,m.branch_id,m.channel) join public.customer_contact_preferences cp on (cp.company_id,cp.branch_id,cp.channel)=(a.company_id,a.branch_id,a.channel) join public.customers c on (c.company_id,c.id)=(cp.company_id,cp.customer_id) join public.customer_branches b on (b.company_id,b.branch_id,b.customer_id)=(cp.company_id,cp.branch_id,cp.customer_id)
 where m.company_id=x.company_id and m.branch_id=x.branch_id and cp.customer_id=x.customer_id and cp.preference='allowed' and a.enabled and m.active and m.template_code='admin.'||x.purpose and c.active and b.active and ((m.channel='whatsapp' and nullif(btrim(c.phone),'') is not null) or (m.channel='email' and nullif(btrim(c.email),'') is not null)) order by case when m.channel='whatsapp' then 0 else 1 end,m.version desc,m.id limit 1;
 if not found then continue; end if;
 insert into public.communications(company_id,branch_id,customer_id,channel,template_id,purpose,admin_offer_id,admin_recovery_entry_id) values(x.company_id,x.branch_id,x.customer_id,ch,t,x.purpose,case when x.purpose='offer' then x.origin end,case when x.purpose='recovery' then x.origin end) on conflict do nothing;
 get diagnostics k=row_count; n:=n+k;
 end loop;
 return n;
end $$;
revoke all on function lc_private.admin_queue_message_tick() from public,anon,authenticated,service_role;
select cron.schedule('liberclick_admin_queue_messages_30min','*/30 * * * *','select lc_private.admin_queue_message_tick()');
