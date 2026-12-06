-- Admin 05i: completar eventos de mensagens e impedir rascunho de reserva redundante.
create function lc_private.admin_replace_booking_draft(p_company uuid,p_branch uuid,p_id uuid,p_purpose text) returns void language plpgsql security invoker set search_path='' as $$
begin
 perform lc_private.admin_auto_drafts(p_company,p_branch,p_id,p_purpose);
 update public.communications c set status='cancelled' where c.company_id=p_company and c.branch_id=p_branch and c.appointment_id=p_id and c.purpose='booking' and c.status='draft'
 and exists(select 1 from public.communications x where x.company_id=p_company and x.branch_id=p_branch and x.appointment_id=p_id and x.customer_id=c.customer_id and x.purpose=p_purpose and x.status not in ('failed','cancelled'));
end $$;
revoke all on function lc_private.admin_replace_booking_draft(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION lc_private.admin_appointment_group_join(p_company uuid, p_branch uuid, p_id uuid, p_customer uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare a public.appointments%rowtype;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_id for update;
 if not found then raise exception 'Grupo indisponível' using errcode='42501'; end if;
 if a.appointment_type<>'group' or a.status not in ('scheduled','confirmed') or a.starts_at<=statement_timestamp() then raise exception 'Grupo encerrado' using errcode='23514'; end if;
 if not exists(select 1 from public.customers c join public.customer_branches b on (b.company_id,b.customer_id)=(c.company_id,c.id) where c.company_id=p_company and c.id=p_customer and c.active and b.branch_id=p_branch and b.active) then raise exception 'Cliente indisponível' using errcode='42501'; end if;
 if exists(select 1 from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_id and customer_id=p_customer) then raise exception 'Participante já registrado' using errcode='23505'; end if;
 if (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_id and status not in ('cancelled','rescheduled'))>=a.capacity then raise exception 'Grupo lotado' using errcode='23514'; end if;
 if exists(select 1 from public.appointments x join public.appointment_participants b on (b.company_id,b.branch_id,b.appointment_id)=(x.company_id,x.branch_id,x.id) where x.company_id=p_company and b.customer_id=p_customer and x.status in ('scheduled','confirmed') and b.status in ('scheduled','confirmed') and x.starts_at<a.ends_at and x.ends_at>a.starts_at) then raise exception 'Cliente já possui agendamento' using errcode='23514'; end if;
 insert into public.appointment_participants(company_id,branch_id,appointment_id,customer_id) values(p_company,p_branch,p_id,p_customer);
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code) values(p_company,p_branch,p_id,auth.uid(),'group_participant_added');
perform lc_private.admin_message_event(p_company,p_branch,p_id,'booking');
end $function$
;
CREATE OR REPLACE FUNCTION lc_private.admin_appointment_reschedule(p_company uuid, p_branch uuid, p_old uuid, p_new uuid, p_calendar uuid, p_start timestamp with time zone, p_end timestamp with time zone, p_expected text, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a public.appointments%rowtype; customer uuid; v_id uuid;
begin
 if auth.uid() is null or not coalesce(lc_private.has_permission(p_company,'scheduling.write',p_branch),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.require_scheduling_write(p_company,p_branch);
 if not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 if p_new is null or p_old=p_new or p_start is null or p_end is null or p_start<=statement_timestamp() or p_end<=p_start or nullif(btrim(p_reason),'') is null then raise exception 'Remarcação inválida' using errcode='22023'; end if;
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_old for update;
 if not found then raise exception 'Agendamento indisponível' using errcode='42501'; end if;
 if a.appointment_type<>'individual' or a.series_id is not null or exists(select 1 from public.appointment_resources where company_id=p_company and branch_id=p_branch and appointment_id=p_old) or (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_old)<>1 then raise exception 'Fluxo específico obrigatório' using errcode='22023'; end if;
 if p_expected is null or a.status<>p_expected or p_expected not in ('scheduled','confirmed') then raise exception 'Estado divergente' using errcode='23514'; end if;
 select customer_id into customer from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_old and status=p_expected;
 if not found then raise exception 'Participante divergente' using errcode='23514'; end if;
 if exists(select 1 from public.appointments where id=p_new) then raise exception 'Identificador já utilizado' using errcode='23505'; end if;
 update public.appointments set status='rescheduled' where id=p_old;
 update public.appointment_participants set status='rescheduled' where company_id=p_company and branch_id=p_branch and appointment_id=p_old;
 v_id:=lc_private.admin_calendar_book(p_company,p_branch,p_new,p_calendar,a.service_id,customer,p_start,p_end);
 update public.appointments set previous_appointment_id=p_old where id=v_id and company_id=p_company and branch_id=p_branch;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code,reason) values(p_company,p_branch,p_old,auth.uid(),'rescheduled',p_reason);
 update public.communications set status='cancelled' where company_id=p_company and branch_id=p_branch and appointment_id=p_old and status='draft' and purpose in ('booking','return','reschedule','reminder');
 perform lc_private.admin_replace_booking_draft(p_company,p_branch,v_id,'reschedule');
 return v_id;
end $function$
;
CREATE OR REPLACE FUNCTION lc_private.admin_appointment_return(p_company uuid, p_branch uuid, p_previous uuid, p_new uuid, p_weeks integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare a public.appointments%rowtype; cust uuid; tz text; target_start timestamptz; target_end timestamptz; v_id uuid;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if p_new is null or p_weeks is null or p_weeks not in (1,2) then raise exception 'Periodicidade inválida' using errcode='22023'; end if;
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_previous for update;
 if not found then raise exception 'Atendimento indisponível' using errcode='42501'; end if;
 if a.status<>'attended' or a.appointment_type<>'individual' or exists(select 1 from public.appointment_resources where company_id=p_company and branch_id=p_branch and appointment_id=p_previous) then raise exception 'Fluxo específico obrigatório' using errcode='23514'; end if;
 select customer_id into cust from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_previous and status='attended';
 if not found or (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_previous)<>1 then raise exception 'Participante inválido' using errcode='23514'; end if;
 if exists(select 1 from public.appointments where company_id=p_company and branch_id=p_branch and previous_appointment_id=p_previous and status not in ('cancelled','rescheduled')) then raise exception 'Retorno já existente' using errcode='23505'; end if;
 select timezone into tz from public.calendars where company_id=p_company and branch_id=p_branch and id=a.calendar_id;
 target_start:=((a.starts_at at time zone tz)+make_interval(days=>7*p_weeks)) at time zone tz;
 target_end:=((a.ends_at at time zone tz)+make_interval(days=>7*p_weeks)) at time zone tz;
 if target_start<=statement_timestamp() or target_end-target_start<>a.ends_at-a.starts_at then raise exception 'Data de retorno inválida' using errcode='23514'; end if;
 if exists(select 1 from public.appointments where id=p_new) then raise exception 'Identificador já utilizado' using errcode='23505'; end if;
 v_id:=lc_private.admin_calendar_book(p_company,p_branch,p_new,a.calendar_id,a.service_id,cust,target_start,target_end);
 update public.appointments set previous_appointment_id=p_previous where company_id=p_company and branch_id=p_branch and id=v_id;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code) values(p_company,p_branch,v_id,auth.uid(),'return_created');
 perform lc_private.admin_replace_booking_draft(p_company,p_branch,v_id,'return');
 return v_id;
end $function$
;
CREATE OR REPLACE FUNCTION lc_private.admin_appointment_return_date(p_company uuid, p_branch uuid, p_previous uuid, p_new uuid, p_date date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare a public.appointments%rowtype; cust uuid; tz text; st timestamptz; en timestamptz;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_previous for update;
 if not found then raise exception 'Atendimento indisponível' using errcode='42501'; end if;
 if a.status<>'attended' or a.appointment_type<>'individual' or a.series_id is not null or p_new is null or p_date is null or not isfinite(p_date) or exists(select 1 from public.appointment_resources where company_id=p_company and branch_id=p_branch and appointment_id=p_previous) then raise exception 'Retorno inválido' using errcode='22023'; end if;
 select customer_id into cust from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_previous and status='attended';
 if not found or (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_previous)<>1 then raise exception 'Participante inválido' using errcode='23514'; end if;
 if exists(select 1 from public.appointments where company_id=p_company and branch_id=p_branch and previous_appointment_id=p_previous and status not in ('cancelled','rescheduled')) or exists(select 1 from public.appointments where id=p_new) then raise exception 'Retorno já existente' using errcode='23505'; end if;
 select timezone into tz from public.calendars where company_id=p_company and branch_id=p_branch and id=a.calendar_id;
 st:=(p_date+(a.starts_at at time zone tz)::time) at time zone tz; en:=st+(a.ends_at-a.starts_at);
 if st<=statement_timestamp() then raise exception 'Data inválida' using errcode='23514'; end if;
 perform lc_private.admin_calendar_book(p_company,p_branch,p_new,a.calendar_id,a.service_id,cust,st,en);
 update public.appointments set previous_appointment_id=p_previous where id=p_new;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code) values(p_company,p_branch,p_new,auth.uid(),'return_created');
 perform lc_private.admin_replace_booking_draft(p_company,p_branch,p_new,'return');
 return p_new;
end $function$
;
CREATE OR REPLACE FUNCTION lc_private.admin_auto_drafts(p_company uuid, p_branch uuid, p_id uuid, p_purpose text)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
end $function$
;
CREATE OR REPLACE FUNCTION lc_private.admin_group_participant_transition(p_company uuid, p_branch uuid, p_id uuid, p_customer uuid, p_expected text, p_next text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare a public.appointments%rowtype;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_id for update;
 if not found then raise exception 'Grupo indisponível' using errcode='42501'; end if;
 if a.appointment_type<>'group' or a.status not in ('scheduled','confirmed') then raise exception 'Grupo encerrado' using errcode='23514'; end if;
 if p_expected is null or p_next is null or not ((p_expected='scheduled' and p_next in ('confirmed','attended','no_show','cancelled')) or (p_expected='confirmed' and p_next in ('attended','no_show','cancelled'))) then raise exception 'Transição inválida' using errcode='22023'; end if;
 if p_next in ('cancelled','no_show') and nullif(btrim(p_reason),'') is null then raise exception 'Justificativa obrigatória' using errcode='22023'; end if;
 if p_next in ('attended','no_show') and a.starts_at>statement_timestamp() then raise exception 'Atendimento futuro' using errcode='23514'; end if;
 update public.appointment_participants set status=p_next where company_id=p_company and branch_id=p_branch and appointment_id=p_id and customer_id=p_customer and status=p_expected;
 if not found then raise exception 'Participante ou estado divergente' using errcode='23514'; end if;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code,reason) values(p_company,p_branch,p_id,auth.uid(),'group_participant_'||p_next,p_reason);
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.group.participant.'||p_next,'customer',p_customer);
 if p_next in ('no_show','cancelled') then
 update public.communications set status='cancelled' where company_id=p_company and branch_id=p_branch and appointment_id=p_id and customer_id=p_customer and status='draft' and purpose in ('booking','return','reschedule','reminder');
 perform lc_private.admin_message_event(p_company,p_branch,p_id,case when p_next='no_show' then 'no_show' else 'cancellation' end);
 end if;
 if p_next='no_show' then perform lc_private.admin_appointment_followup(p_company,p_branch,p_id,p_customer); end if;
end $function$
;
CREATE OR REPLACE FUNCTION lc_private.admin_reminder_tick()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare x record; n integer:=0;
begin
 for x in select a.company_id,a.branch_id,a.id from public.appointments a
 where a.status in ('scheduled','confirmed') and a.starts_at>statement_timestamp() and a.starts_at<=statement_timestamp()+interval '24 hours'
 and exists(select 1 from public.appointment_events e where (e.company_id,e.branch_id,e.appointment_id)=(a.company_id,a.branch_id,a.id) and e.event_code='admin_booking_origin')
 order by a.company_id,a.starts_at,a.id
 loop
 perform 1 from public.companies where id=x.company_id for update;
 n:=n+lc_private.admin_auto_drafts(x.company_id,x.branch_id,x.id,'reminder');
 end loop;
 return n;
end $function$
;
