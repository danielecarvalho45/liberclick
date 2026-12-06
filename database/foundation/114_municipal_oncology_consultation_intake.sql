create function lc_private.open_municipal_consultation(
 p_company uuid,p_branch uuid,p_center uuid,p_citizen uuid,p_service uuid,p_version uuid,
 p_key uuid,p_summary text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 request lc_private.municipal_regulation_requests%rowtype;
begin
 if lc_private.has_permission(p_company,'municipal.regulation.documents.write',p_branch) then
  select staff.id into actor from public.staff staff
  join public.staff_branches branch on (branch.company_id,branch.staff_id)=(staff.company_id,staff.id)
  where (staff.company_id,staff.user_id,branch.branch_id)=(p_company,auth.uid(),p_branch)
    and staff.active and branch.active;
 end if;
 if actor is null then raise exception 'consultation intake access denied' using errcode='42501'; end if;
 if not exists (
  select from lc_private.municipal_citizens citizen
  join public.customer_branches branch on (branch.company_id,branch.customer_id)=(citizen.company_id,citizen.customer_id)
  join public.customers customer on (customer.company_id,customer.id)=(citizen.company_id,citizen.customer_id)
  where (citizen.company_id,citizen.id,branch.branch_id)=(p_company,p_citizen,p_branch)
    and branch.active and customer.active
 ) then raise exception 'citizen not available in requesting unit' using errcode='23514'; end if;
 insert into lc_private.municipal_regulation_requests(
  company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,service_id,
  modality,request_key,requested_at,clinical_justification,consultation_protocol_version_id)
 values(p_company,p_center,p_citizen,p_branch,actor,p_service,'oncology',p_key,clock_timestamp(),p_summary,p_version)
 on conflict (company_id,request_key) do nothing
 returning * into request;
 if not found then
  select * into strict request from lc_private.municipal_regulation_requests
  where (company_id,request_key)=(p_company,p_key);
  if (request.center_id,request.citizen_id,request.requesting_branch_id,request.requesting_staff_id,
      request.service_id,request.clinical_justification,request.consultation_protocol_version_id)
     is distinct from (p_center,p_citizen,p_branch,actor,p_service,p_summary,p_version) then
   raise exception 'request identifier already in use' using errcode='23505';
  end if;
 else
  insert into lc_private.municipal_sus_document_requirements(
   company_id,consultation_request_id,consultation_protocol_version_id,document_code,rule_ref,required,actor_staff_id,recorded_at)
  select p_company,request.id,p_version,rule.key,rule.value,true,actor,clock_timestamp()
  from lc_private.municipal_regulation_protocol_versions version
  cross join lateral jsonb_each_text(version.consultation_document_rules) rule
  where (version.company_id,version.id)=(p_company,p_version);
 end if;
 return request.id;
end
$$;

create function lc_private.add_municipal_consultation_requirement(
 p_company uuid,p_request uuid,p_code text,p_rule text,p_required boolean
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 version_id uuid;
 requirement lc_private.municipal_sus_document_requirements%rowtype;
begin
 actor:=lc_private.consultation_document_actor(p_company,p_request,true);
 if actor is null then raise exception 'document access denied' using errcode='42501'; end if;
 select consultation_protocol_version_id into version_id
 from lc_private.municipal_regulation_requests where (company_id,id)=(p_company,p_request) for update;
 if version_id is null then raise exception 'request has no consultation protocol' using errcode='23514'; end if;
 if p_required and not exists (
  select from lc_private.municipal_regulation_protocol_versions version
  where (version.company_id,version.id)=(p_company,version_id)
    and version.consultation_document_rules->>p_code=p_rule
 ) then raise exception 'mandatory document must be defined by the applicable protocol' using errcode='23514'; end if;
 insert into lc_private.municipal_sus_document_requirements(
  company_id,consultation_request_id,consultation_protocol_version_id,document_code,rule_ref,required,actor_staff_id,recorded_at)
 values(p_company,p_request,version_id,p_code,p_rule,p_required,actor,clock_timestamp())
 on conflict (company_id,consultation_request_id,consultation_protocol_version_id,document_code) do nothing
 returning * into requirement;
 if not found then
  select * into strict requirement from lc_private.municipal_sus_document_requirements existing
  where (existing.company_id,existing.consultation_request_id,existing.consultation_protocol_version_id,existing.document_code)=
    (p_company,p_request,version_id,p_code);
  if (requirement.rule_ref,requirement.required) is distinct from (p_rule,p_required) then
   raise exception 'document requirement already recorded with different parameters' using errcode='23505';
  end if;
 end if;
 return requirement.id;
end
$$;

create function lc_private.assign_municipal_consultation(
 p_company uuid,p_request uuid,p_regulator uuid,p_assignment uuid,p_until timestamptz,p_reason text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 request lc_private.municipal_regulation_requests%rowtype;
 previous lc_private.municipal_regulation_assignments%rowtype;
begin
 actor:=lc_private.consultation_document_actor(p_company,p_request,true);
 if actor is null then raise exception 'consultation assignment access denied' using errcode='42501'; end if;
 select * into strict request from lc_private.municipal_regulation_requests
 where (company_id,id)=(p_company,p_request) for update;
 if not lc_private.municipal_consultation_documents_complete(p_company,p_request,request.consultation_protocol_version_id)
    or p_until is null then
  raise exception 'assignment requires document review and a finite validity' using errcode='23514';
 end if;
 select * into previous from lc_private.municipal_regulation_assignments where (company_id,id)=(p_company,p_assignment);
 if found then
  if (previous.request_id,previous.regulator_id,previous.assigned_by,upper(previous.assignment_window),previous.reason)
     is distinct from (p_request,p_regulator,actor,p_until,p_reason) then
   raise exception 'assignment identifier already in use' using errcode='23505';
  end if;
  return previous.id;
 end if;
 insert into lc_private.municipal_regulation_assignments(
  company_id,id,request_id,center_id,regulator_id,assigned_by,assignment_window,reason)
 values(p_company,p_assignment,p_request,request.center_id,p_regulator,actor,
  tstzrange(clock_timestamp(),p_until,'[)'),p_reason);
 return p_assignment;
end
$$;

create function lc_private.municipal_consultation_regulator(p_company uuid,p_request uuid,p_assignment uuid)
returns uuid language sql stable security invoker set search_path='' as $$
 select regulator.staff_id
 from lc_private.municipal_regulation_assignments assigned
 join lc_private.municipal_regulators regulator
   on (regulator.company_id,regulator.id,regulator.center_id)=(assigned.company_id,assigned.regulator_id,assigned.center_id)
 join lc_private.municipal_regulation_requests request
   on (request.company_id,request.id)=(assigned.company_id,assigned.request_id)
 where (assigned.company_id,assigned.request_id,assigned.id)=(p_company,p_request,p_assignment)
   and request.consultation_protocol_version_id is not null
   and assigned.assignment_window @> statement_timestamp()
   and lc_private.has_permission(p_company,'municipal.regulation.documents.review',regulator.branch_id)
   and regulator.staff_id=lc_private.consultation_document_actor(p_company,p_request,false)
   and (regulator.branch_id=request.requesting_branch_id or exists (
    select from lc_private.municipal_delegations delegation
    where (delegation.company_id,delegation.branch_id,delegation.user_id)=
       (p_company,request.requesting_branch_id,auth.uid())
      and delegation.purpose='administrative_regulation'
      and statement_timestamp()>=delegation.valid_from and statement_timestamp()<delegation.valid_until
      and not exists (
       select from lc_private.municipal_delegation_revocations revoked
       where (revoked.company_id,revoked.authorization_id)=(delegation.company_id,delegation.id)
      )
   ))
$$;

create function lc_private.classify_municipal_consultation(
 p_company uuid,p_request uuid,p_assignment uuid,p_decision uuid,p_criterion uuid,
 p_category uuid,p_specialty uuid,p_justification text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 version_id uuid;
 previous lc_private.municipal_regulation_classifications%rowtype;
 existing lc_private.municipal_regulation_classifications%rowtype;
 active_entry uuid;
 active_specialty uuid;
 active_category uuid;
 demand_id uuid;
 decision_time timestamptz;
begin
 actor:=lc_private.municipal_consultation_regulator(p_company,p_request,p_assignment);
 if actor is null then raise exception 'medical regulation access denied' using errcode='42501'; end if;
 select consultation_protocol_version_id into version_id
 from lc_private.municipal_regulation_requests where (company_id,id)=(p_company,p_request) for update;
 select * into existing from lc_private.municipal_regulation_classifications where (company_id,id)=(p_company,p_decision);
 if found then
  if (existing.request_id,existing.assignment_id,existing.criterion_id,existing.consultation_specialty_category_id,
      existing.consultation_specialty_id,existing.justification)
     is distinct from (p_request,p_assignment,p_criterion,p_category,p_specialty,p_justification) then
   raise exception 'classification identifier already in use' using errcode='23505';
  end if;
  return existing.id;
 end if;
 select * into previous from lc_private.municipal_regulation_classifications classification
 where (classification.company_id,classification.request_id)=(p_company,p_request)
   and not exists (select from lc_private.municipal_regulation_classifications newer
                   where (newer.company_id,newer.supersedes_id)=(p_company,classification.id));
 select entry.id,demand.specialty_category_id,demand.specialty_id into active_entry,active_category,active_specialty
 from lc_private.municipal_regulation_queue_entries entry
 join lc_private.municipal_regulation_demand_items demand on (demand.company_id,demand.id)=(entry.company_id,entry.demand_id)
 where (entry.company_id,entry.request_id)=(p_company,p_request)
  and not exists (select from lc_private.municipal_regulation_queue_withdrawals removal
                  where (removal.company_id,removal.entry_id)=(p_company,entry.id));
 decision_time:=clock_timestamp();
 insert into lc_private.municipal_regulation_classifications(
  company_id,id,request_id,assignment_id,version_id,criterion_id,classified_at,justification,
  supersedes_id,consultation_specialty_category_id,consultation_specialty_id)
 values(p_company,p_decision,p_request,p_assignment,version_id,p_criterion,decision_time,p_justification,
  previous.id,p_category,p_specialty);
 if active_entry is not null and (active_category,active_specialty) is distinct from (p_category,p_specialty) then
  if exists (
   select from lc_private.municipal_contingency_reservations reservation
   where (reservation.company_id,reservation.queue_entry_id)=(p_company,active_entry)
     and not exists (select from lc_private.municipal_contingency_releases released
                     where (released.company_id,released.reservation_id)=(p_company,reservation.id))
  ) then raise exception 'resolve existing provider reservation before changing the destination' using errcode='23514'; end if;
  insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
  values(p_company,active_entry,decision_time,actor,'transferred',p_justification);
  active_entry:=null;
 end if;
 if p_specialty is not null and active_entry is null then
  insert into lc_private.municipal_regulation_demand_items(
   company_id,request_id,item_key,demand_kind,specialty_category_id,specialty_id,quantity,clinical_detail,recorded_at)
  values(p_company,p_request,gen_random_uuid(),'consultation',p_category,p_specialty,1,p_justification,decision_time)
  returning id into demand_id;
  insert into lc_private.municipal_regulation_queue_entries(
   company_id,request_id,demand_id,classification_id,enrolled_at,enrolled_by)
  values(p_company,p_request,demand_id,p_decision,decision_time,actor);
 end if;
 return p_decision;
end
$$;

create function public.municipal_open_consultation(
 p_company uuid,p_branch uuid,p_center uuid,p_citizen uuid,p_service uuid,p_version uuid,p_key uuid,p_summary text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.open_municipal_consultation(p_company,p_branch,p_center,p_citizen,p_service,p_version,p_key,p_summary)
$$;
create function public.municipal_add_consultation_requirement(
 p_company uuid,p_request uuid,p_code text,p_rule text,p_required boolean
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.add_municipal_consultation_requirement(p_company,p_request,p_code,p_rule,p_required)
$$;
create function public.municipal_assign_consultation(
 p_company uuid,p_request uuid,p_regulator uuid,p_assignment uuid,p_until timestamptz,p_reason text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.assign_municipal_consultation(p_company,p_request,p_regulator,p_assignment,p_until,p_reason)
$$;
create function public.municipal_classify_consultation(
 p_company uuid,p_request uuid,p_assignment uuid,p_decision uuid,p_criterion uuid,
 p_category uuid,p_specialty uuid,p_justification text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.classify_municipal_consultation(
  p_company,p_request,p_assignment,p_decision,p_criterion,p_category,p_specialty,p_justification)
$$;

revoke all on function lc_private.municipal_consultation_regulator(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;
do $$
declare endpoint regprocedure;
begin
 foreach endpoint in array array[
  'lc_private.open_municipal_consultation(uuid,uuid,uuid,uuid,uuid,uuid,uuid,text)'::regprocedure,
  'lc_private.add_municipal_consultation_requirement(uuid,uuid,text,text,boolean)'::regprocedure,
  'lc_private.assign_municipal_consultation(uuid,uuid,uuid,uuid,timestamptz,text)'::regprocedure,
  'lc_private.classify_municipal_consultation(uuid,uuid,uuid,uuid,uuid,uuid,uuid,text)'::regprocedure,
  'public.municipal_open_consultation(uuid,uuid,uuid,uuid,uuid,uuid,uuid,text)'::regprocedure,
  'public.municipal_add_consultation_requirement(uuid,uuid,text,text,boolean)'::regprocedure,
  'public.municipal_assign_consultation(uuid,uuid,uuid,uuid,timestamptz,text)'::regprocedure,
  'public.municipal_classify_consultation(uuid,uuid,uuid,uuid,uuid,uuid,uuid,text)'::regprocedure
 ] loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',endpoint);
  execute format('grant execute on function %s to authenticated',endpoint);
 end loop;
end
$$;

create function lc_private.request_municipal_consultation_complement(
 p_company uuid,p_request uuid,p_assignment uuid,p_complement uuid,p_information text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 old_complement lc_private.municipal_regulation_complement_requests%rowtype;
begin
 if lc_private.municipal_consultation_regulator(p_company,p_request,p_assignment) is null then
  raise exception 'medical regulation access denied' using errcode='42501';
 end if;
 perform 1 from lc_private.municipal_regulation_requests where (company_id,id)=(p_company,p_request) for update;
 insert into lc_private.municipal_regulation_complement_requests(
  company_id,id,request_id,assignment_id,requested_at,information_required)
 values(p_company,p_complement,p_request,p_assignment,clock_timestamp(),p_information)
 on conflict (company_id,id) do nothing;
 if not found then
  select * into strict old_complement from lc_private.municipal_regulation_complement_requests
  where (company_id,id)=(p_company,p_complement);
  if (old_complement.request_id,old_complement.assignment_id,old_complement.information_required)
     is distinct from (p_request,p_assignment,p_information) then
   raise exception 'complement identifier already in use' using errcode='23505';
  end if;
 end if;
 return p_complement;
end
$$;

create function lc_private.respond_municipal_consultation_complement(
 p_company uuid,p_request uuid,p_complement uuid,p_response uuid,p_message text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 old_response lc_private.municipal_regulation_complement_responses%rowtype;
begin
 actor:=lc_private.consultation_document_actor(p_company,p_request,true);
 if actor is null then raise exception 'consultation complement access denied' using errcode='42501'; end if;
 perform 1 from lc_private.municipal_regulation_requests where (company_id,id)=(p_company,p_request) for update;
 if not exists (
  select from lc_private.municipal_regulation_complement_requests
  where (company_id,id,request_id)=(p_company,p_complement,p_request)
 ) then raise exception 'complement belongs to another consultation' using errcode='23514'; end if;
 insert into lc_private.municipal_regulation_complement_responses(
  company_id,id,complement_id,actor_staff_id,responded_at,response_text)
 values(p_company,p_response,p_complement,actor,clock_timestamp(),p_message)
 on conflict (company_id,id) do nothing;
 if not found then
  select * into strict old_response from lc_private.municipal_regulation_complement_responses
  where (company_id,id)=(p_company,p_response);
  if (old_response.complement_id,old_response.actor_staff_id,old_response.response_text)
     is distinct from (p_complement,actor,p_message) then
   raise exception 'complement response identifier already in use' using errcode='23505';
  end if;
 end if;
 return p_response;
end
$$;

create function public.municipal_request_consultation_complement(
 p_company uuid,p_request uuid,p_assignment uuid,p_complement uuid,p_information text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.request_municipal_consultation_complement(p_company,p_request,p_assignment,p_complement,p_information)
$$;
create function public.municipal_respond_consultation_complement(
 p_company uuid,p_request uuid,p_complement uuid,p_response uuid,p_message text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.respond_municipal_consultation_complement(p_company,p_request,p_complement,p_response,p_message)
$$;
revoke all on function lc_private.request_municipal_consultation_complement(uuid,uuid,uuid,uuid,text),
 lc_private.respond_municipal_consultation_complement(uuid,uuid,uuid,uuid,text),
 public.municipal_request_consultation_complement(uuid,uuid,uuid,uuid,text),
 public.municipal_respond_consultation_complement(uuid,uuid,uuid,uuid,text)
 from public,anon,authenticated,service_role;
grant execute on function lc_private.request_municipal_consultation_complement(uuid,uuid,uuid,uuid,text),
 lc_private.respond_municipal_consultation_complement(uuid,uuid,uuid,uuid,text),
 public.municipal_request_consultation_complement(uuid,uuid,uuid,uuid,text),
 public.municipal_respond_consultation_complement(uuid,uuid,uuid,uuid,text)
 to authenticated;

create function lc_private.register_municipal_consultation_citizen(
 p_company uuid,p_branch uuid,p_customer uuid,p_display_name text
) returns uuid language plpgsql security definer set search_path='' as $$
declare citizen uuid;
begin
 if not lc_private.has_permission(p_company,'municipal.regulation.documents.write',p_branch)
    or not exists (
     select from public.staff staff join public.staff_branches branch
       on (branch.company_id,branch.staff_id)=(staff.company_id,staff.id)
     where (staff.company_id,staff.user_id,branch.branch_id)=(p_company,auth.uid(),p_branch)
       and staff.active and branch.active
    ) then raise exception 'citizen intake access denied' using errcode='42501'; end if;
 perform 1 from lc_private.municipal_health_units
 where (company_id,branch_id)=(p_company,p_branch) and active for share;
 if not found then raise exception 'requesting unit unavailable' using errcode='23514'; end if;
 insert into public.customers(id,company_id,display_name)
 values(p_customer,p_company,p_display_name) on conflict(id) do nothing;
 if found then
  insert into public.customer_branches(company_id,branch_id,customer_id) values(p_company,p_branch,p_customer);
 elsif not exists (
  select from public.customers customer
  join public.customer_branches branch on (branch.company_id,branch.customer_id)=(customer.company_id,customer.id)
  where (customer.company_id,customer.id,branch.branch_id)=(p_company,p_customer,p_branch)
    and customer.active and branch.active and customer.display_name=p_display_name
 ) then raise exception 'customer identifier already in use' using errcode='23505'; end if;
 insert into lc_private.municipal_citizens(company_id,customer_id) values(p_company,p_customer)
 on conflict(company_id,customer_id) do nothing returning id into citizen;
 if citizen is null then
  select id into strict citizen from lc_private.municipal_citizens
  where (company_id,customer_id)=(p_company,p_customer);
 end if;
 return citizen;
end
$$;

create function lc_private.find_municipal_consultation_citizens(p_company uuid,p_branch uuid,p_name text)
returns table(citizen_id uuid,customer_id uuid,display_name text) language sql stable security definer set search_path='' as $$
 select citizen.id,customer.id,customer.display_name
 from lc_private.municipal_citizens citizen
 join public.customers customer on (customer.company_id,customer.id)=(citizen.company_id,citizen.customer_id)
 join public.customer_branches branch on (branch.company_id,branch.customer_id)=(customer.company_id,customer.id)
 where (citizen.company_id,branch.branch_id)=(p_company,p_branch)
   and customer.active and branch.active and length(btrim(p_name))>=2
   and strpos(lower(customer.display_name),lower(btrim(p_name)))>0
   and lc_private.has_permission(p_company,'municipal.regulation.documents.write',p_branch)
   and exists (
    select from public.staff staff join public.staff_branches placement
      on (placement.company_id,placement.staff_id)=(staff.company_id,staff.id)
    where (staff.company_id,staff.user_id,placement.branch_id)=(p_company,auth.uid(),p_branch)
      and staff.active and placement.active
   )
 order by customer.display_name,customer.id
 limit 50
$$;

create function public.municipal_register_consultation_citizen(
 p_company uuid,p_branch uuid,p_customer uuid,p_display_name text
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.register_municipal_consultation_citizen(p_company,p_branch,p_customer,p_display_name)
$$;
create function public.municipal_find_consultation_citizens(p_company uuid,p_branch uuid,p_name text)
returns table(citizen_id uuid,customer_id uuid,display_name text) language sql stable security invoker set search_path='' as $$
 select * from lc_private.find_municipal_consultation_citizens(p_company,p_branch,p_name)
$$;
revoke all on function lc_private.register_municipal_consultation_citizen(uuid,uuid,uuid,text),
 lc_private.find_municipal_consultation_citizens(uuid,uuid,text),
 public.municipal_register_consultation_citizen(uuid,uuid,uuid,text),
 public.municipal_find_consultation_citizens(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.register_municipal_consultation_citizen(uuid,uuid,uuid,text),
 lc_private.find_municipal_consultation_citizens(uuid,uuid,text),
 public.municipal_register_consultation_citizen(uuid,uuid,uuid,text),
 public.municipal_find_consultation_citizens(uuid,uuid,text) to authenticated;

create function lc_private.list_municipal_consultation_documents(p_company uuid,p_request uuid)
returns table(requirement_id uuid,document_code text,required boolean,object_name text,
 issuer text,issuer_registration text,review_status text,verification_method text)
language sql stable security definer set search_path='' as $$
 select requirement.id,requirement.document_code,requirement.required,
  lc_private.consultation_document_name(p_company,p_request,evidence.opaque_reference),
  evidence.external_issuer,evidence.external_issuer_registration,
  case when evidence.id is null then 'missing' else coalesce(review.event_kind,'pending') end,
  review.verification_method
 from lc_private.municipal_sus_document_requirements requirement
 left join lateral (
  select registered.id,registered.opaque_reference,registered.external_issuer,registered.external_issuer_registration
  from lc_private.municipal_sus_document_evidence registered
  where (registered.company_id,registered.requirement_id)=(requirement.company_id,requirement.id)
  order by registered.version_no desc limit 1
 ) evidence on true
 left join lc_private.municipal_sus_document_events review
  on (review.company_id,review.evidence_id)=(requirement.company_id,evidence.id)
 where (requirement.company_id,requirement.consultation_request_id)=(p_company,p_request)
   and lc_private.consultation_document_actor(p_company,p_request,false) is not null
 order by requirement.document_code,requirement.id
$$;
create function public.municipal_consultation_documents(p_company uuid,p_request uuid)
returns table(requirement_id uuid,document_code text,required boolean,object_name text,
 issuer text,issuer_registration text,review_status text,verification_method text)
language sql stable security invoker set search_path='' as $$
 select * from lc_private.list_municipal_consultation_documents(p_company,p_request)
$$;
revoke all on function lc_private.list_municipal_consultation_documents(uuid,uuid),
 public.municipal_consultation_documents(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function lc_private.list_municipal_consultation_documents(uuid,uuid),
 public.municipal_consultation_documents(uuid,uuid) to authenticated;
