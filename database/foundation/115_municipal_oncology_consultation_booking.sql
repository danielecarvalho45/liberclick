insert into public.permissions(code,description,scope,module_code) values
 ('municipal.regulation.booking','Agendar e registrar comunicação de consulta regulada','branch','health_municipal');

alter table public.communications
 add column regulation_confirmation_id uuid,
 add foreign key(company_id,regulation_confirmation_id)
   references lc_private.municipal_booking_confirmations(company_id,id);
create index municipal_consultation_communication_confirmation_idx
 on public.communications(company_id,regulation_confirmation_id)
 where regulation_confirmation_id is not null;

create function lc_private.municipal_consultation_booking_actor(p_company uuid,p_queue uuid)
returns uuid language sql stable security invoker set search_path='' as $$
 select staff.id
 from lc_private.municipal_regulation_queue_entries entry
 join lc_private.municipal_regulation_requests request
   on (request.company_id,request.id)=(entry.company_id,entry.request_id)
 join lc_private.municipal_regulation_centers center
   on (center.company_id,center.id)=(request.company_id,request.center_id)
 join public.staff staff on staff.company_id=center.company_id and staff.user_id=(select auth.uid())
 join public.staff_branches branch on (branch.company_id,branch.staff_id,branch.branch_id)=(center.company_id,staff.id,center.branch_id)
 where (entry.company_id,entry.id)=(p_company,p_queue)
  and request.consultation_protocol_version_id is not null and staff.active and branch.active and center.active
  and lc_private.has_permission(p_company,'municipal.regulation.booking',center.branch_id)
$$;

create function lc_private.reserve_municipal_consultation(
 p_company uuid,p_queue uuid,p_offer uuid,p_outbound uuid,p_inbound uuid,
 p_referral uuid,p_reservation uuid,p_expires timestamptz,p_reason text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 requested_branch uuid;
 center_branch uuid;
 service uuid;
 credential uuid;
 old_reservation lc_private.municipal_contingency_reservations%rowtype;
 at_time timestamptz;
begin
 actor:=lc_private.municipal_consultation_booking_actor(p_company,p_queue);
 if actor is null then raise exception 'consultation booking access denied' using errcode='42501'; end if;
 select request.requesting_branch_id,center.branch_id,request.service_id
 into strict requested_branch,center_branch,service
 from lc_private.municipal_regulation_queue_entries entry
 join lc_private.municipal_regulation_requests request
   on (request.company_id,request.id)=(entry.company_id,entry.request_id)
 join lc_private.municipal_regulation_centers center
   on (center.company_id,center.id)=(request.company_id,request.center_id)
 where (entry.company_id,entry.id)=(p_company,p_queue) for update of request;
 select * into old_reservation from lc_private.municipal_contingency_reservations
 where (company_id,id)=(p_company,p_reservation);
 if found then
  if (old_reservation.queue_entry_id,old_reservation.offer_id,old_reservation.referral_id,
      old_reservation.expires_at,old_reservation.actor_staff_id,old_reservation.contingency_reason)
     is distinct from (p_queue,p_offer,p_referral,p_expires,actor,p_reason)
     or not exists (
      select from lc_private.municipal_portal_referrals referral
      where (referral.company_id,referral.id,referral.outbound_authorization_id,referral.inbound_authorization_id)=
        (p_company,p_referral,p_outbound,p_inbound)
     ) then raise exception 'reservation identifier already in use' using errcode='23505'; end if;
  return old_reservation.id;
 end if;
 select credential_id into credential from lc_private.municipal_regulation_offers where (company_id,id)=(p_company,p_offer);
 if credential is null then raise exception 'provider offer required' using errcode='23514'; end if;
 at_time:=clock_timestamp();
 insert into lc_private.municipal_portal_referrals(
  company_id,id,queue_entry_id,credential_id,service_id,branch_id,
  outbound_authorization_id,inbound_authorization_id,actor_staff_id,referral_key,sent_at,expires_at)
 values(p_company,p_referral,p_queue,credential,service,center_branch,
  p_outbound,p_inbound,actor,p_referral,at_time,p_expires);
 insert into lc_private.municipal_contingency_reservations(
  company_id,id,referral_id,queue_entry_id,offer_id,branch_id,reservation_key,
  quantity,reserved_at,expires_at,actor_staff_id,contingency_reason)
 values(p_company,p_reservation,p_referral,p_queue,p_offer,requested_branch,p_reservation,
  1,at_time,p_expires,actor,p_reason);
 return p_reservation;
end
$$;

create function lc_private.confirm_municipal_consultation(
 p_company uuid,p_queue uuid,p_reservation uuid,p_evidence uuid,p_confirmation uuid,
 p_start timestamptz,p_end timestamptz,p_appointment_branch uuid,p_appointment uuid,p_reason text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 referral uuid;
 previous lc_private.municipal_booking_confirmations%rowtype;
begin
 actor:=lc_private.municipal_consultation_booking_actor(p_company,p_queue);
 if actor is null then raise exception 'consultation booking access denied' using errcode='42501'; end if;
 perform 1 from lc_private.municipal_regulation_requests request
 join lc_private.municipal_regulation_queue_entries entry
   on (entry.company_id,entry.request_id)=(request.company_id,request.id)
 where (entry.company_id,entry.id)=(p_company,p_queue) for update of request;
 select * into previous from lc_private.municipal_booking_confirmations where (company_id,id)=(p_company,p_confirmation);
 if found then
  if (previous.queue_entry_id,previous.reservation_id,previous.evidence_id,previous.actor_staff_id,
      previous.scheduled_start,previous.scheduled_end,previous.appointment_branch_id,previous.appointment_id,previous.justification)
      is distinct from (p_queue,p_reservation,p_evidence,actor,p_start,p_end,p_appointment_branch,p_appointment,p_reason) then
   raise exception 'confirmation identifier already in use' using errcode='23505';
  end if;
  return previous.id;
 end if;
 select referral_id into strict referral from lc_private.municipal_contingency_reservations
 where (company_id,id,queue_entry_id)=(p_company,p_reservation,p_queue);
 insert into lc_private.municipal_booking_confirmations(
  company_id,id,queue_entry_id,referral_id,evidence_id,reservation_id,confirmation_key,actor_staff_id,
  confirmed_at,scheduled_start,scheduled_end,appointment_branch_id,appointment_id,justification)
 values(p_company,p_confirmation,p_queue,referral,p_evidence,p_reservation,p_confirmation,actor,
  clock_timestamp(),p_start,p_end,p_appointment_branch,p_appointment,p_reason);
 return p_confirmation;
end
$$;

create function lc_private.record_municipal_consultation_contact(
 p_company uuid,p_confirmation uuid,p_communication uuid,p_channel text,p_result text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 queue_id uuid;
 patient_customer uuid;
 request_branch uuid;
 appointment_id uuid;
 existing public.communications%rowtype;
begin
 select entry.id,citizen.customer_id,request.requesting_branch_id,
   case when confirmation.appointment_branch_id=request.requesting_branch_id then confirmation.appointment_id end
 into queue_id,patient_customer,request_branch,appointment_id
 from lc_private.municipal_booking_confirmations confirmation
 join lc_private.municipal_regulation_queue_entries entry
   on (entry.company_id,entry.id)=(confirmation.company_id,confirmation.queue_entry_id)
 join lc_private.municipal_regulation_requests request
   on (request.company_id,request.id)=(entry.company_id,entry.request_id)
 join lc_private.municipal_citizens citizen
   on (citizen.company_id,citizen.id)=(request.company_id,request.citizen_id)
 where (confirmation.company_id,confirmation.id)=(p_company,p_confirmation);
 if lc_private.municipal_consultation_booking_actor(p_company,queue_id) is null
    or not lc_private.has_permission(p_company,'municipal.regulation.booking',request_branch) then
  raise exception 'consultation communication access denied' using errcode='42501';
 end if;
 if not exists (
  select from public.communication_channels channel
  where (channel.company_id,channel.branch_id,channel.channel)=(p_company,request_branch,p_channel) and channel.enabled
 ) or exists (
  select from public.customer_contact_preferences preference
  where (preference.company_id,preference.branch_id,preference.customer_id,preference.channel)=
     (p_company,request_branch,patient_customer,p_channel)
    and preference.preference='declined'
 ) then raise exception 'communication channel unavailable' using errcode='23514'; end if;
 if p_result is null or p_result not in ('delivered','failed') then
  raise exception 'record the observed delivery result' using errcode='23514';
 end if;
 insert into public.communications(id,company_id,branch_id,customer_id,channel,appointment_id,created_by,
   status,purpose,regulation_confirmation_id)
 values(p_communication,p_company,request_branch,patient_customer,p_channel,appointment_id,
  auth.uid(),p_result,'municipal_consultation_confirmation',p_confirmation)
 on conflict(id) do nothing;
 if found then
  insert into public.communication_attempts(company_id,branch_id,communication_id,attempt_number,status)
  values(p_company,request_branch,p_communication,1,p_result);
 else
  select * into strict existing from public.communications where id=p_communication;
  if (existing.company_id,existing.branch_id,existing.regulation_confirmation_id,existing.channel,existing.status,existing.created_by)
     is distinct from (p_company,request_branch,p_confirmation,p_channel,p_result,auth.uid()) then
   raise exception 'communication identifier already in use' using errcode='23505';
  end if;
 end if;
 return p_communication;
end
$$;

create function public.municipal_reserve_consultation(
 p_company uuid,p_queue uuid,p_offer uuid,p_outbound uuid,p_inbound uuid,
 p_referral uuid,p_reservation uuid,p_expires timestamptz,p_reason text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.reserve_municipal_consultation(
  p_company,p_queue,p_offer,p_outbound,p_inbound,p_referral,p_reservation,p_expires,p_reason)
$$;
create function public.municipal_confirm_consultation(
 p_company uuid,p_queue uuid,p_reservation uuid,p_evidence uuid,p_confirmation uuid,
 p_start timestamptz,p_end timestamptz,p_appointment_branch uuid,p_appointment uuid,p_reason text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.confirm_municipal_consultation(
  p_company,p_queue,p_reservation,p_evidence,p_confirmation,p_start,p_end,p_appointment_branch,p_appointment,p_reason)
$$;
create function public.municipal_record_consultation_contact(
 p_company uuid,p_confirmation uuid,p_communication uuid,p_channel text,p_result text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.record_municipal_consultation_contact(p_company,p_confirmation,p_communication,p_channel,p_result)
$$;

revoke all on function lc_private.municipal_consultation_booking_actor(uuid,uuid)
 from public,anon,authenticated,service_role;
do $$
declare endpoint regprocedure;
begin
 foreach endpoint in array array[
  'lc_private.reserve_municipal_consultation(uuid,uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,text)'::regprocedure,
  'lc_private.confirm_municipal_consultation(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,uuid,uuid,text)'::regprocedure,
  'lc_private.record_municipal_consultation_contact(uuid,uuid,uuid,text,text)'::regprocedure,
  'public.municipal_reserve_consultation(uuid,uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,text)'::regprocedure,
  'public.municipal_confirm_consultation(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,uuid,uuid,text)'::regprocedure,
  'public.municipal_record_consultation_contact(uuid,uuid,uuid,text,text)'::regprocedure
 ] loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',endpoint);
  execute format('grant execute on function %s to authenticated',endpoint);
 end loop;
end
$$;

alter table lc_private.municipal_portal_responses
 add column consultation_scheduled_window tstzrange,
 add constraint municipal_consultation_provider_window_check check (
  consultation_scheduled_window is null or (
   response_kind='accepted' and not isempty(consultation_scheduled_window)
   and not lower_inf(consultation_scheduled_window) and not upper_inf(consultation_scheduled_window)
   and lower_inc(consultation_scheduled_window) and not upper_inc(consultation_scheduled_window)
   and lower(consultation_scheduled_window)>=responded_at
  )
 );

create function lc_private.record_provider_consultation_response(
 p_company uuid,p_referral uuid,p_delegation uuid,p_response uuid,
 p_window tstzrange,p_decline_reason text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 referral lc_private.municipal_portal_referrals%rowtype;
 stored lc_private.municipal_portal_responses%rowtype;
 response_kind text := case when p_window is null then 'declined' else 'accepted' end;
begin
 select r.* into referral
 from lc_private.municipal_portal_referrals r
 join lc_private.municipal_regulation_queue_entries entry
   on (entry.company_id,entry.id)=(r.company_id,r.queue_entry_id)
 join lc_private.municipal_regulation_requests request
   on (request.company_id,request.id)=(entry.company_id,entry.request_id)
 join lc_private.municipal_portal_delegations delegation
   on (delegation.company_id,delegation.id,delegation.credential_id,delegation.service_id)=
      (r.company_id,p_delegation,r.credential_id,r.service_id)
 join public.staff staff
   on (staff.company_id,staff.id,staff.user_id)=(delegation.partner_company_id,delegation.partner_staff_id,auth.uid())
 where (r.company_id,r.id)=(p_company,p_referral) and request.consultation_protocol_version_id is not null
   and lc_private.member_branch(delegation.partner_company_id,delegation.partner_branch_id);
 if not found then raise exception 'provider response access denied' using errcode='42501'; end if;
 insert into lc_private.municipal_portal_responses(
  company_id,id,referral_id,delegation_id,credential_id,service_id,response_key,response_kind,
  reason_code,responded_at,consultation_scheduled_window)
 values(p_company,p_response,p_referral,p_delegation,referral.credential_id,referral.service_id,p_response,response_kind,
  p_decline_reason,clock_timestamp(),p_window)
 on conflict (company_id,id) do nothing;
 if not found then
  select * into strict stored from lc_private.municipal_portal_responses where (company_id,id)=(p_company,p_response);
  if (stored.referral_id,stored.delegation_id,stored.response_kind,stored.reason_code,stored.consultation_scheduled_window)
     is distinct from (p_referral,p_delegation,response_kind,p_decline_reason,p_window) then
   raise exception 'provider response identifier already in use' using errcode='23505';
  end if;
 end if;
 return p_response;
end
$$;

create function lc_private.reconcile_municipal_consultation_response(
 p_company uuid,p_queue uuid,p_response uuid,p_evidence uuid,p_reference text,p_hash text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 response lc_private.municipal_portal_responses%rowtype;
 existing lc_private.municipal_booking_evidence%rowtype;
begin
 actor:=lc_private.municipal_consultation_booking_actor(p_company,p_queue);
 if actor is null then raise exception 'consultation booking access denied' using errcode='42501'; end if;
 select reply.* into strict response from lc_private.municipal_portal_responses reply
 join lc_private.municipal_portal_referrals referral on (referral.company_id,referral.id)=(reply.company_id,reply.referral_id)
 where (reply.company_id,reply.id,referral.queue_entry_id)=(p_company,p_response,p_queue)
   and reply.response_kind in ('accepted','declined','complement_requested');
 insert into lc_private.municipal_booking_evidence(
  company_id,id,referral_id,portal_response_id,decision,provider_reference,evidence_hash,
  actor_staff_id,received_at,recorded_at)
 values(p_company,p_evidence,response.referral_id,p_response,response.response_kind,p_reference,p_hash,
  actor,response.responded_at,clock_timestamp())
 on conflict (company_id,id) do nothing;
 if not found then
  select * into strict existing from lc_private.municipal_booking_evidence where (company_id,id)=(p_company,p_evidence);
  if (existing.portal_response_id,existing.actor_staff_id,existing.provider_reference,existing.evidence_hash)
     is distinct from (p_response,actor,p_reference,p_hash) then
   raise exception 'booking evidence identifier already in use' using errcode='23505';
  end if;
 end if;
 return p_evidence;
end
$$;

create function lc_private.guard_municipal_consultation_confirmed_time()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if exists (
  select from lc_private.municipal_regulation_queue_entries entry
  join lc_private.municipal_regulation_requests request
    on (request.company_id,request.id)=(entry.company_id,entry.request_id)
  where (entry.company_id,entry.id)=(new.company_id,new.queue_entry_id)
    and request.consultation_protocol_version_id is not null
 ) and not exists (
  select from lc_private.municipal_booking_evidence evidence
  join lc_private.municipal_portal_responses reply on (reply.company_id,reply.id)=(evidence.company_id,evidence.portal_response_id)
  where (evidence.company_id,evidence.id)=(new.company_id,new.evidence_id)
    and reply.consultation_scheduled_window=tstzrange(new.scheduled_start,new.scheduled_end,'[)')
 ) then raise exception 'confirmed appointment time must match the delegated provider response' using errcode='23514'; end if;
 return new;
end
$$;
create trigger municipal_consultation_confirmed_time_guard before insert
 on lc_private.municipal_booking_confirmations for each row
 execute function lc_private.guard_municipal_consultation_confirmed_time();

create function public.municipal_provider_consultation_response(
 p_company uuid,p_referral uuid,p_delegation uuid,p_response uuid,p_window tstzrange,p_decline_reason text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.record_provider_consultation_response(p_company,p_referral,p_delegation,p_response,p_window,p_decline_reason)
$$;
create function public.municipal_reconcile_consultation_response(
 p_company uuid,p_queue uuid,p_response uuid,p_evidence uuid,p_reference text,p_hash text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.reconcile_municipal_consultation_response(p_company,p_queue,p_response,p_evidence,p_reference,p_hash)
$$;
revoke all on function lc_private.guard_municipal_consultation_confirmed_time(),
 lc_private.record_provider_consultation_response(uuid,uuid,uuid,uuid,tstzrange,text),
 lc_private.reconcile_municipal_consultation_response(uuid,uuid,uuid,uuid,text,text),
 public.municipal_provider_consultation_response(uuid,uuid,uuid,uuid,tstzrange,text),
 public.municipal_reconcile_consultation_response(uuid,uuid,uuid,uuid,text,text)
 from public,anon,authenticated,service_role;
grant execute on function lc_private.record_provider_consultation_response(uuid,uuid,uuid,uuid,tstzrange,text),
 lc_private.reconcile_municipal_consultation_response(uuid,uuid,uuid,uuid,text,text),
 public.municipal_provider_consultation_response(uuid,uuid,uuid,uuid,tstzrange,text),
 public.municipal_reconcile_consultation_response(uuid,uuid,uuid,uuid,text,text)
 to authenticated;

create function lc_private.municipal_consultation_inbox(p_company uuid,p_branch uuid)
returns table(request_id uuid,citizen_id uuid,requested_at timestamptz,assignment_id uuid,
 classification_id uuid,queue_id uuid,confirmation_id uuid,stage text)
language sql stable security definer set search_path='' as $$
 select request.id,request.citizen_id,request.requested_at,assignment.id,classification.id,
   case when released.current or confirmation.id is not null then entry.id end,confirmation.id,
   case when confirmation.id is not null then 'confirmed'
        when released.current then 'ready_for_booking'
        when pending.unanswered then 'complement_required'
        when assignment.id is not null then 'medical_review'
        else 'document_intake' end
 from lc_private.municipal_regulation_requests request
 join lc_private.municipal_regulation_centers center
   on (center.company_id,center.id)=(request.company_id,request.center_id)
 left join lc_private.municipal_regulation_assignments assignment
   on (assignment.company_id,assignment.request_id)=(request.company_id,request.id)
   and assignment.assignment_window @> statement_timestamp()
 left join lc_private.municipal_regulation_classifications classification
   on (classification.company_id,classification.request_id)=(request.company_id,request.id)
   and not exists (select from lc_private.municipal_regulation_classifications next
                   where (next.company_id,next.supersedes_id)=(classification.company_id,classification.id))
 left join lc_private.municipal_regulation_queue_entries entry
   on (entry.company_id,entry.request_id)=(request.company_id,request.id)
   and not exists (select from lc_private.municipal_regulation_queue_withdrawals removed
                   where (removed.company_id,removed.entry_id)=(entry.company_id,entry.id))
 left join lc_private.municipal_booking_confirmations confirmation
   on (confirmation.company_id,confirmation.queue_entry_id)=(entry.company_id,entry.id)
 cross join lateral (select entry.id is not null and
   lc_private.municipal_consultation_queue_released(request.company_id,request.id,entry.demand_id)) released(current)
 cross join lateral (select exists (
  select from lc_private.municipal_regulation_complement_requests complement
  where (complement.company_id,complement.request_id)=(request.company_id,request.id)
    and not exists (select from lc_private.municipal_regulation_complement_responses response
                    where (response.company_id,response.complement_id)=(complement.company_id,complement.id))
 )) pending(unanswered)
 where request.company_id=p_company and request.consultation_protocol_version_id is not null
  and (
   (request.requesting_branch_id=p_branch and lc_private.consultation_document_actor(p_company,request.id,true) is not null)
   or (center.branch_id=p_branch and lc_private.municipal_consultation_regulator(p_company,request.id,assignment.id) is not null)
   or (center.branch_id=p_branch and (released.current or confirmation.id is not null)
       and lc_private.municipal_consultation_booking_actor(p_company,entry.id) is not null)
  )
 order by request.requested_at,request.id
$$;

create function public.municipal_consultation_inbox(p_company uuid,p_branch uuid)
returns table(request_id uuid,citizen_id uuid,requested_at timestamptz,assignment_id uuid,
 classification_id uuid,queue_id uuid,confirmation_id uuid,stage text)
language sql stable security invoker set search_path='' as $$
 select * from lc_private.municipal_consultation_inbox(p_company,p_branch)
$$;
revoke all on function lc_private.municipal_consultation_inbox(uuid,uuid),
 public.municipal_consultation_inbox(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function lc_private.municipal_consultation_inbox(uuid,uuid),
 public.municipal_consultation_inbox(uuid,uuid) to authenticated;
