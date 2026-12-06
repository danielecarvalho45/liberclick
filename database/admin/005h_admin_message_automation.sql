-- Admin 05h: automação de rascunhos, exclusivamente eventos originados no Admin.
create function lc_private.admin_auto_drafts(p_company uuid,p_branch uuid,p_id uuid,p_purpose text) returns integer language plpgsql security invoker set search_path='' as $$
declare n integer;
begin
 if p_purpose not in ('booking','return','reminder','no_show','cancellation','reschedule') then return 0; end if;
 if not coalesce(lc_private.module_is_entitled(p_company,p_branch,'admin'),false) or not coalesce(lc_private.module_is_entitled(p_company,p_branch,'scheduling'),false) then return 0; end if;
 insert into public.communications(company_id,branch_id,customer_id,channel,template_id,appointment_id,purpose,status)
 select p_company,p_branch,x.customer_id,x.channel,x.template_id,p_id,p_purpose,'draft'
 from (
 select distinct on (b.customer_id) b.customer_id,t.channel,t.id template_id
 from public.appointment_participants b
 join public.appointments a on (a.company_id,a.branch_id,a.id)=(b.company_id,b.branch_id,b.appointment_id)
 join public.customers c on (c.company_id,c.id)=(b.company_id,b.customer_id)
 join public.customer_contact_preferences cp on (cp.company_id,cp.branch_id,cp.customer_id)=(b.company_id,b.branch_id,b.customer_id)
 join public.communication_channels ch on (ch.company_id,ch.branch_id,ch.channel)=(cp.company_id,cp.branch_id,cp.channel)
 join public.message_templates t on (t.company_id,t.branch_id,t.channel)=(ch.company_id,ch.branch_id,ch.channel)
 where b.company_id=p_company and b.branch_id=p_branch and b.appointment_id=p_id and c.active and cp.preference='allowed' and ch.enabled and t.active and t.template_code='admin.'||p_purpose
 and ((t.channel='whatsapp' and nullif(btrim(c.phone),'') is not null) or (t.channel='email' and nullif(btrim(c.email),'') is not null))
 and ((p_purpose='no_show' and b.status='no_show') or (p_purpose='cancellation' and b.status='cancelled') or (p_purpose in ('booking','return','reminder','reschedule') and a.status in ('scheduled','confirmed') and b.status in ('scheduled','confirmed') and a.starts_at>statement_timestamp()))
 order by b.customer_id,case when t.channel='whatsapp' then 0 else 1 end,t.version desc,t.id
 ) x
 where not exists(select 1 from public.communications q where q.company_id=p_company and q.branch_id=p_branch and q.appointment_id=p_id and q.customer_id=x.customer_id and q.purpose=p_purpose and q.status not in ('failed','cancelled'));
 get diagnostics n=row_count;
 return n;
end $$;
revoke all on function lc_private.admin_auto_drafts(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;

-- Chamada exclusivamente pelas RPCs administrativas autorizadas, após a operação.
create function lc_private.admin_message_event(p_company uuid,p_branch uuid,p_id uuid,p_purpose text) returns void language plpgsql security invoker set search_path='' as $$
begin
 perform lc_private.admin_auto_drafts(p_company,p_branch,p_id,p_purpose);
end $$;
revoke all on function lc_private.admin_message_event(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;

-- Lembretes automáticos de 24h para agendamentos marcados explicitamente pelo Admin.
create function lc_private.admin_reminder_tick() returns integer language plpgsql security invoker set search_path='' as $$
declare x record; n integer:=0;
begin
 for x in select a.company_id,a.branch_id,a.id from public.appointments a
 where a.status in ('scheduled','confirmed') and a.starts_at>statement_timestamp() and a.starts_at<=statement_timestamp()+interval '24 hours'
 and exists(select 1 from public.appointment_events e where (e.company_id,e.branch_id,e.appointment_id)=(a.company_id,a.branch_id,a.id) and e.event_code='admin_booking_origin')
 order by a.starts_at,a.id limit 500
 loop
 perform 1 from public.companies where id=x.company_id for update;
 n:=n+lc_private.admin_auto_drafts(x.company_id,x.branch_id,x.id,'reminder');
 end loop;
 return n;
end $$;
revoke all on function lc_private.admin_reminder_tick() from public,anon,authenticated,service_role;

create or replace function lc_private.admin_calendar_book(p_company uuid,p_branch uuid,p_id uuid,p_calendar uuid,p_service uuid,p_customer uuid,p_start timestamptz,p_end timestamptz) returns uuid language plpgsql security definer set search_path='' as $$ begin
 if not coalesce(lc_private.has_permission(p_company,'scheduling.write',p_branch),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Agendamento não autorizado' using errcode='42501'; end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.require_scheduling_write(p_company,p_branch);
 if exists(select 1 from public.appointments a join public.appointment_participants b on (a.company_id,a.branch_id,a.id)=(b.company_id,b.branch_id,b.appointment_id) where (a.company_id,a.branch_id,a.id,a.calendar_id,a.service_id,b.customer_id,a.starts_at,a.ends_at)=(p_company,p_branch,p_id,p_calendar,p_service,p_customer,p_start,p_end)) then return p_id; end if;
 if not lc_private.admin_calendar_available(p_company,p_branch,p_calendar,p_start,p_end) then raise exception 'Horário indisponível' using errcode='23514'; end if;
 if exists(select 1 from public.appointments a join public.appointment_participants b on (a.company_id,a.branch_id,a.id)=(b.company_id,b.branch_id,b.appointment_id) where a.company_id=p_company and b.customer_id=p_customer and a.status in ('scheduled','confirmed') and b.status in ('scheduled','confirmed') and a.starts_at<p_end and a.ends_at>p_start) then raise exception 'Cliente já possui agendamento' using errcode='23514'; end if;
 perform lc_private.scheduling_book(p_company,p_branch,p_id,p_calendar,p_service,p_customer,p_start,p_end);
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code) values(p_company,p_branch,p_id,auth.uid(),'admin_booking_origin');
 perform lc_private.admin_message_event(p_company,p_branch,p_id,'booking');
 return p_id;
end $$;
-- Admin 05: transições individuais e remarcação atômica, sem alterar fluxos municipais.
create or replace function lc_private.admin_appointment_transition(p_company uuid,p_branch uuid,p_id uuid,p_expected text,p_next text,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare a public.appointments%rowtype;
begin
 if auth.uid() is null or not coalesce(lc_private.has_permission(p_company,'scheduling.write',p_branch),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.require_scheduling_write(p_company,p_branch);
 if not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_id for update;
 if not found then raise exception 'Agendamento indisponível' using errcode='42501'; end if;
 if a.appointment_type<>'individual' or (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_id)<>1 then raise exception 'Fluxo individual obrigatório' using errcode='22023'; end if;
 if p_expected is null or p_next is null or a.status<>p_expected then raise exception 'Estado divergente' using errcode='23514'; end if;
 if not ((p_expected='scheduled' and p_next in ('confirmed','cancelled','attended','no_show')) or (p_expected='confirmed' and p_next in ('attended','no_show','cancelled'))) then raise exception 'Transição inválida' using errcode='22023'; end if;
 if p_next in ('cancelled','no_show') and nullif(btrim(p_reason),'') is null then raise exception 'Justificativa obrigatória' using errcode='22023'; end if;
 if p_next in ('attended','no_show') and a.starts_at>statement_timestamp() then raise exception 'Atendimento ainda não iniciado' using errcode='23514'; end if;
 update public.appointment_participants set status=p_next where company_id=p_company and branch_id=p_branch and appointment_id=p_id and status=p_expected;
 if not found then raise exception 'Estado do participante divergente' using errcode='23514'; end if;
 update public.appointments set status=p_next where company_id=p_company and branch_id=p_branch and id=p_id;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code,reason) values(p_company,p_branch,p_id,auth.uid(),p_next,p_reason);
 if p_next in ('no_show','cancelled') then perform lc_private.admin_message_event(p_company,p_branch,p_id,case when p_next='no_show' then 'no_show' else 'cancellation' end); end if;
 if p_next='no_show' then perform lc_private.admin_appointment_followup(p_company,p_branch,p_id,(select customer_id from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_id)); end if;
end $$;


select cron.schedule('liberclick_admin_reminders_30min','*/30 * * * *','select lc_private.admin_reminder_tick()');