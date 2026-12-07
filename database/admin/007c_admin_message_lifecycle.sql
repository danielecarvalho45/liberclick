-- Admin 07c: revisão explícita e cancelamento auditado, sem alegar entrega.
create function lc_private.admin_message_reprocess(p_company uuid,p_branch uuid,p_message uuid,p_reason text) returns void language plpgsql security definer set search_path='' as $$
declare m public.communications%rowtype; t uuid; ch text;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if nullif(btrim(p_reason),'') is null or length(p_reason)>500 then raise exception 'Justificativa inválida' using errcode='22023'; end if;
 select * into m from public.communications where company_id=p_company and branch_id=p_branch and id=p_message and status in ('draft','failed','cancelled') and regulation_confirmation_id is null;
 if not found then raise exception 'Mensagem indisponível' using errcode='42501'; end if;
 if exists(select 1 from public.communication_attempts where company_id=p_company and branch_id=p_branch and communication_id=m.id and status in ('manual_opened','submitted','delivered','unknown')) then raise exception 'Envio anterior incerto ou realizado' using errcode='23514'; end if;
 if m.admin_offer_id is not null then
 if not exists(select 1 from public.service_offers o where o.company_id=p_company and o.branch_id=p_branch and o.id=m.admin_offer_id and o.customer_id=m.customer_id and o.status='pending' and o.expires_at>clock_timestamp()) then raise exception 'Oferta encerrada' using errcode='23514'; end if;
 elsif m.admin_recovery_entry_id is not null then
 if not exists(select 1 from public.queue_entries e join public.service_queues q on (q.company_id,q.branch_id,q.id)=(e.company_id,e.branch_id,e.queue_id) where e.company_id=p_company and e.branch_id=p_branch and e.id=m.admin_recovery_entry_id and e.customer_id=m.customer_id and e.status in ('waiting','in_progress') and q.active and q.queue_type='recovery') then raise exception 'Resgate encerrado' using errcode='23514'; end if;
 elsif m.appointment_id is not null and m.purpose in ('booking','return','reminder','reschedule','no_show','cancellation') then
 if not exists(select 1 from public.appointments a join public.appointment_participants b on (b.company_id,b.branch_id,b.appointment_id)=(a.company_id,a.branch_id,a.id) join public.appointment_events e on (e.company_id,e.branch_id,e.appointment_id)=(a.company_id,a.branch_id,a.id) where a.company_id=p_company and a.branch_id=p_branch and a.id=m.appointment_id and b.customer_id=m.customer_id and e.event_code='admin_booking_origin' and ((m.purpose='no_show' and b.status='no_show') or (m.purpose='cancellation' and b.status='cancelled') or (m.purpose in ('booking','return','reminder','reschedule') and a.status in ('scheduled','confirmed') and b.status in ('scheduled','confirmed') and a.starts_at>clock_timestamp()))) then raise exception 'Agendamento indisponível' using errcode='23514'; end if;
 if exists(select 1 from public.communications x where x.company_id=p_company and x.branch_id=p_branch and x.appointment_id=m.appointment_id and x.customer_id=m.customer_id and x.purpose=m.purpose and x.id<>m.id and x.status not in ('failed','cancelled')) then raise exception 'Mensagem duplicada' using errcode='23505'; end if;
 else raise exception 'Origem não administrativa' using errcode='42501'; end if;
 select mt.id,mt.channel into t,ch from public.message_templates mt join public.communication_channels cc on (cc.company_id,cc.branch_id,cc.channel)=(mt.company_id,mt.branch_id,mt.channel) join public.customer_contact_preferences cp on (cp.company_id,cp.branch_id,cp.channel)=(cc.company_id,cc.branch_id,cc.channel) join public.customers c on (c.company_id,c.id)=(cp.company_id,cp.customer_id) join public.customer_branches b on (b.company_id,b.branch_id,b.customer_id)=(cp.company_id,cp.branch_id,cp.customer_id) where mt.company_id=p_company and mt.branch_id=p_branch and cp.customer_id=m.customer_id and cp.preference='allowed' and cc.enabled and mt.active and mt.template_code='admin.'||m.purpose and c.active and b.active and ((mt.channel='whatsapp' and nullif(btrim(c.phone),'') is not null) or (mt.channel='email' and nullif(btrim(c.email),'') is not null)) order by case when mt.channel='whatsapp' then 0 else 1 end,mt.version desc,mt.id limit 1;
 if not found then raise exception 'Nenhum canal autorizado' using errcode='42501'; end if;
 update public.communications set template_id=t,channel=ch,status='draft' where id=m.id;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id,commercial_details) values(p_company,auth.uid(),'admin.message.reprocessed','communication',m.id,jsonb_build_object('reason',btrim(p_reason),'previous_template',m.template_id,'previous_status',m.status,'previous_channel',m.channel));
end $$;
create function lc_private.admin_message_cancel(p_company uuid,p_branch uuid,p_message uuid,p_reason text) returns void language plpgsql security definer set search_path='' as $$
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if nullif(btrim(p_reason),'') is null or length(p_reason)>500 then raise exception 'Justificativa inválida' using errcode='22023'; end if;
 update public.communications m set status='cancelled' where m.company_id=p_company and m.branch_id=p_branch and m.id=p_message and m.status in ('draft','queued','failed') and m.regulation_confirmation_id is null and (m.admin_offer_id is not null or m.admin_recovery_entry_id is not null or (m.purpose in ('booking','return','reminder','reschedule','no_show','cancellation') and exists(select 1 from public.appointment_events e where (e.company_id,e.branch_id,e.appointment_id)=(m.company_id,m.branch_id,m.appointment_id) and e.event_code='admin_booking_origin'))) and not exists(select 1 from public.communication_attempts a where (a.company_id,a.branch_id,a.communication_id)=(m.company_id,m.branch_id,m.id) and a.status in ('manual_opened','submitted','delivered','unknown'));
 if not found then raise exception 'Mensagem indisponível ou envio incerto' using errcode='42501'; end if;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id,commercial_details) values(p_company,auth.uid(),'admin.message.cancelled','communication',p_message,jsonb_build_object('reason',btrim(p_reason)));
end $$;
revoke all on function lc_private.admin_message_reprocess(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_message_reprocess(uuid,uuid,uuid,text) to authenticated;
create function public.admin_message_reprocess(p_company uuid,p_branch uuid,p_message uuid,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_message_reprocess(p_company,p_branch,p_message,p_reason) $$;
revoke all on function public.admin_message_reprocess(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_message_reprocess(uuid,uuid,uuid,text) to authenticated;
revoke all on function lc_private.admin_message_cancel(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_message_cancel(uuid,uuid,uuid,text) to authenticated;
create function public.admin_message_cancel(p_company uuid,p_branch uuid,p_message uuid,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_message_cancel(p_company,p_branch,p_message,p_reason) $$;
revoke all on function public.admin_message_cancel(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_message_cancel(uuid,uuid,uuid,text) to authenticated;