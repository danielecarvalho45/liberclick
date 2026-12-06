-- Reuse the documentation journal for requests before a SUS authorization exists.
alter table lc_private.municipal_sus_document_requirements
 alter column link_id drop not null,
 add column consultation_request_id uuid,
 add column consultation_protocol_version_id uuid,
 add constraint municipal_document_requirement_scope check (
   num_nonnulls(link_id,consultation_request_id)=1
   and (consultation_request_id is null)=(consultation_protocol_version_id is null)),
 add foreign key(company_id,consultation_request_id)
   references lc_private.municipal_regulation_requests(company_id,id),
 add foreign key(company_id,consultation_protocol_version_id)
   references lc_private.municipal_regulation_protocol_versions(company_id,id),
 add unique(company_id,consultation_request_id,consultation_protocol_version_id,document_code),
 add unique(company_id,id,consultation_request_id);
create index municipal_consult_doc_protocol_idx
 on lc_private.municipal_sus_document_requirements(company_id,consultation_protocol_version_id)
 where consultation_protocol_version_id is not null;

alter table lc_private.municipal_sus_document_evidence
 alter column link_id drop not null,
 add column consultation_request_id uuid,
 add column external_issuer text,
 add column external_issuer_registration text,
 add constraint municipal_document_evidence_scope check (
   num_nonnulls(link_id,consultation_request_id)=1
   and case when consultation_request_id is null
     then external_issuer is null and external_issuer_registration is null
     else external_issuer is not null and length(btrim(external_issuer))>0
       and external_issuer_registration is not null and length(btrim(external_issuer_registration))>0
       and signer_staff_id is null
   end),
 add foreign key(company_id,requirement_id,consultation_request_id)
   references lc_private.municipal_sus_document_requirements(company_id,id,consultation_request_id),
 add unique(company_id,id,requirement_id,consultation_request_id);
create unique index municipal_consult_doc_object_idx
 on lc_private.municipal_sus_document_evidence(company_id,consultation_request_id,opaque_reference)
 where consultation_request_id is not null;

alter table lc_private.municipal_sus_document_events
 alter column link_id drop not null,
 add column consultation_request_id uuid,
 add column verification_method text,
 add constraint municipal_document_event_scope check (
   num_nonnulls(link_id,consultation_request_id)=1
   and case when consultation_request_id is not null and event_kind='accepted'
     then verification_method is not null and length(btrim(verification_method))>0
     else verification_method is null
   end),
 add foreign key(company_id,evidence_id,requirement_id,consultation_request_id)
   references lc_private.municipal_sus_document_evidence(company_id,id,requirement_id,consultation_request_id);

-- The file is managed by the Storage API. The journal contains the object identifier only.
insert into storage.buckets(id,name,public)
values ('municipal-consultation-documents','municipal-consultation-documents',false);

insert into public.permissions(code,description,scope,module_code) values
 ('municipal.regulation.documents.write','Registrar e conferir documentação regulatória','branch','health_municipal'),
 ('municipal.regulation.documents.review','Consultar documentação para avaliação regulatória','branch','health_municipal');

create function lc_private.consultation_document_name(company_id uuid,request_id uuid,object_id uuid)
returns text language sql immutable strict security invoker set search_path='' as $$
 select company_id::text||'/'||request_id::text||'/'||object_id::text
$$;

create function lc_private.consultation_document_actor(p_company uuid,p_request uuid,p_write boolean)
returns uuid language sql stable security invoker set search_path='' as $$
 select actor.id
 from lc_private.municipal_regulation_requests request
 join lc_private.municipal_regulation_centers center
   on (center.company_id,center.id)=(request.company_id,request.center_id)
 join public.staff actor on actor.company_id=request.company_id and actor.user_id=(select auth.uid())
 join public.staff_branches branch on (branch.company_id,branch.staff_id)=(actor.company_id,actor.id)
 where (request.company_id,request.id)=(p_company,p_request)
   and actor.active and branch.active and center.active
   and (
     (branch.branch_id=request.requesting_branch_id and
      lc_private.has_permission(p_company,'municipal.regulation.documents.write',branch.branch_id))
     or (not p_write and branch.branch_id=center.branch_id and
      (center.branch_id=request.requesting_branch_id or exists (
       select from lc_private.municipal_delegations delegation
       where (delegation.company_id,delegation.branch_id,delegation.user_id)=
         (request.company_id,request.requesting_branch_id,actor.user_id)
         and delegation.purpose='administrative_regulation'
         and statement_timestamp()>=delegation.valid_from and statement_timestamp()<delegation.valid_until
         and not exists (
          select from lc_private.municipal_delegation_revocations revocation
          where (revocation.company_id,revocation.authorization_id)=(delegation.company_id,delegation.id)
         )
      )) and
      lc_private.has_permission(p_company,'municipal.regulation.documents.review',branch.branch_id)
      and exists (
       select from lc_private.municipal_regulation_assignments assignment
       join lc_private.municipal_regulators regulator
         on (regulator.company_id,regulator.id)=(assignment.company_id,assignment.regulator_id)
       join lc_private.health_professional_registrations registration
         on (registration.company_id,registration.id,registration.staff_id,registration.category_id)=
            (regulator.company_id,regulator.registration_id,regulator.staff_id,regulator.category_id)
       where (assignment.company_id,assignment.request_id,regulator.staff_id)=(p_company,p_request,actor.id)
         and assignment.assignment_window @> statement_timestamp()
         and regulator.validity @> (statement_timestamp() at time zone 'America/Sao_Paulo')::date
         and registration.verification_status='verified' and registration.verified_at<=statement_timestamp()
         and (registration.valid_until is null or
              registration.valid_until>=(statement_timestamp() at time zone 'America/Sao_Paulo')::date)
      )
     )
   )
 limit 1
$$;

create function lc_private.consultation_document_object_access(p_name text,p_upload boolean)
returns boolean language sql stable security definer set search_path='' as $$
 select exists (
  select from lc_private.municipal_sus_document_evidence evidence
  where evidence.consultation_request_id is not null
    and lc_private.consultation_document_name(evidence.company_id,evidence.consultation_request_id,evidence.opaque_reference)=p_name
    and case when p_upload then
      evidence.actor_staff_id=lc_private.consultation_document_actor(evidence.company_id,evidence.consultation_request_id,true)
      and not exists (
        select from lc_private.municipal_sus_document_events decision
        where (decision.company_id,decision.evidence_id)=(evidence.company_id,evidence.id)
      )
    else lc_private.consultation_document_actor(evidence.company_id,evidence.consultation_request_id,false) is not null
    end
 )
$$;

create index municipal_consult_doc_path_idx
 on lc_private.municipal_sus_document_evidence
 (lc_private.consultation_document_name(company_id,consultation_request_id,opaque_reference))
 where consultation_request_id is not null;

create policy municipal_consultation_documents_read on storage.objects
 for select to authenticated using (
  bucket_id='municipal-consultation-documents'
  and lc_private.consultation_document_object_access(name,false)
 );
create policy municipal_consultation_documents_upload on storage.objects
 for insert to authenticated with check (
  bucket_id='municipal-consultation-documents'
  and lc_private.consultation_document_object_access(name,true)
 );

create function lc_private.guard_municipal_consultation_document()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 request lc_private.municipal_regulation_requests%rowtype;
 requirement lc_private.municipal_sus_document_requirements%rowtype;
 current_evidence lc_private.municipal_sus_document_evidence%rowtype;
begin
 select * into request from lc_private.municipal_regulation_requests
 where (company_id,id)=(new.company_id,new.consultation_request_id) for update;
 if not found or request.modality<>'oncology' or new.recorded_at<request.requested_at
   or not lc_private.clinical_documentation_actor_active(
       request.company_id,request.requesting_branch_id,new.actor_staff_id) then
  raise exception 'invalid consultation document scope or actor' using errcode='23514';
 end if;
 if tg_table_name='municipal_sus_document_requirements' then
  if not exists (
   select from lc_private.municipal_regulation_protocol_versions version
   join lc_private.municipal_regulation_protocols protocol
     on (protocol.company_id,protocol.id)=(version.company_id,version.protocol_id)
   where (version.company_id,version.id)=(new.company_id,new.consultation_protocol_version_id)
     and (protocol.center_id,protocol.modality)=(request.center_id,request.modality)
     and version.validity @> (request.requested_at at time zone 'America/Sao_Paulo')::date
  ) then raise exception 'document requirement outside applicable protocol' using errcode='23514'; end if;
  return new;
 end if;
 select * into requirement from lc_private.municipal_sus_document_requirements
 where (company_id,id,consultation_request_id)=(new.company_id,new.requirement_id,request.id);
 if not found or new.recorded_at<requirement.recorded_at then
  raise exception 'invalid consultation document requirement' using errcode='23514';
 end if;
 select * into current_evidence from lc_private.municipal_sus_document_evidence
 where (company_id,requirement_id)=(new.company_id,new.requirement_id)
 order by version_no desc limit 1;
 if tg_table_name='municipal_sus_document_evidence' then
  if new.version_no<>coalesce(current_evidence.version_no,0)+1 or
     (current_evidence.id is not null and (
       current_evidence.recorded_at>new.recorded_at or not exists (
        select from lc_private.municipal_sus_document_events decision
        where (decision.company_id,decision.evidence_id)=(new.company_id,current_evidence.id)
          and decision.event_kind in ('returned','rejected') and decision.recorded_at<=new.recorded_at
       )
     )) then raise exception 'invalid consultation document version sequence' using errcode='23514'; end if;
  return new;
 end if;
 if current_evidence.id is distinct from new.evidence_id or current_evidence.recorded_at>new.recorded_at then
  raise exception 'decision requires latest submitted document' using errcode='23514';
 end if;
 if new.event_kind='accepted' and not exists (
  select from storage.objects object
  where object.bucket_id='municipal-consultation-documents'
    and object.name=lc_private.consultation_document_name(new.company_id,request.id,current_evidence.opaque_reference)
 ) then raise exception 'document must be uploaded before acceptance' using errcode='23514'; end if;
 if new.complement_id is not null and not exists (
  select from lc_private.municipal_regulation_complement_requests complement
  where (complement.company_id,complement.id,complement.request_id)=(new.company_id,new.complement_id,request.id)
    and complement.requested_at<=new.recorded_at
 ) then raise exception 'complement belongs to another consultation' using errcode='23514'; end if;
 return new;
end
$$;

do $$
declare journal_table text;
begin
 foreach journal_table in array array['municipal_sus_document_requirements','municipal_sus_document_evidence','municipal_sus_document_events']
 loop
  execute format('drop trigger municipal_sus_document_guard on lc_private.%I',journal_table);
  execute format('create trigger municipal_sus_document_guard before insert on lc_private.%I
    for each row when (new.link_id is not null) execute function lc_private.guard_municipal_sus_document()',journal_table);
  execute format('create trigger municipal_consultation_document_guard before insert on lc_private.%I
    for each row when (new.consultation_request_id is not null) execute function lc_private.guard_municipal_consultation_document()',journal_table);
 end loop;
end
$$;

revoke all on function lc_private.consultation_document_name(uuid,uuid,uuid),
 lc_private.consultation_document_actor(uuid,uuid,boolean),
 lc_private.consultation_document_object_access(text,boolean),
 lc_private.guard_municipal_consultation_document() from public,anon,authenticated,service_role;
grant execute on function lc_private.consultation_document_object_access(text,boolean) to authenticated;

create function lc_private.register_consultation_document(
 p_company uuid,p_request uuid,p_requirement uuid,p_object uuid,
 p_document_hash text,p_external_issuer text,p_external_registration text
) returns text language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 existing lc_private.municipal_sus_document_evidence%rowtype;
 next_version integer;
begin
 actor:=lc_private.consultation_document_actor(p_company,p_request,true);
 if actor is null then raise exception 'document access denied' using errcode='42501'; end if;
 perform 1 from lc_private.municipal_regulation_requests where (company_id,id)=(p_company,p_request) for update;
 select * into existing from lc_private.municipal_sus_document_evidence
 where (company_id,consultation_request_id,opaque_reference)=(p_company,p_request,p_object);
 if found then
  if (existing.requirement_id,existing.actor_staff_id,existing.document_hash,
      existing.external_issuer,existing.external_issuer_registration) is distinct from
     (p_requirement,actor,p_document_hash,p_external_issuer,p_external_registration) then
   raise exception 'document identifier already in use' using errcode='23505';
  end if;
  return lc_private.consultation_document_name(p_company,p_request,p_object);
 end if;
 select coalesce(max(version_no),0)+1 into next_version
 from lc_private.municipal_sus_document_evidence
 where (company_id,requirement_id,consultation_request_id)=(p_company,p_requirement,p_request);
 insert into lc_private.municipal_sus_document_evidence(
   company_id,consultation_request_id,requirement_id,version_no,document_hash,opaque_reference,
   actor_staff_id,recorded_at,signature_claim,external_issuer,external_issuer_registration)
 values(p_company,p_request,p_requirement,next_version,p_document_hash,p_object,
   actor,clock_timestamp(),'not_declared',p_external_issuer,p_external_registration);
 return lc_private.consultation_document_name(p_company,p_request,p_object);
end
$$;

create function lc_private.review_consultation_document(
 p_company uuid,p_request uuid,p_object uuid,p_key uuid,p_decision text,
 p_reason text,p_verification_method text,p_complement uuid
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid;
 evidence lc_private.municipal_sus_document_evidence%rowtype;
 previous lc_private.municipal_sus_document_events%rowtype;
 decision_id uuid;
begin
 actor:=lc_private.consultation_document_actor(p_company,p_request,true);
 if actor is null then raise exception 'document access denied' using errcode='42501'; end if;
 perform 1 from lc_private.municipal_regulation_requests where (company_id,id)=(p_company,p_request) for update;
 select * into strict evidence from lc_private.municipal_sus_document_evidence
 where (company_id,consultation_request_id,opaque_reference)=(p_company,p_request,p_object);
 select * into previous from lc_private.municipal_sus_document_events
 where (company_id,event_key)=(p_company,p_key);
 if found then
  if (previous.evidence_id,previous.actor_staff_id,previous.event_kind,previous.reason,
      previous.verification_method,previous.complement_id) is distinct from
     (evidence.id,actor,p_decision,p_reason,p_verification_method,p_complement) then
   raise exception 'document decision identifier already in use' using errcode='23505';
  end if;
  return previous.id;
 end if;
 insert into lc_private.municipal_sus_document_events(
   company_id,consultation_request_id,requirement_id,evidence_id,event_key,event_kind,
   reason,actor_staff_id,recorded_at,verification_method,complement_id)
 values(p_company,p_request,evidence.requirement_id,evidence.id,p_key,p_decision,
   p_reason,actor,clock_timestamp(),p_verification_method,p_complement)
 returning id into decision_id;
 return decision_id;
end
$$;

create function public.municipal_register_consultation_document(
 p_company uuid,p_request uuid,p_requirement uuid,p_object uuid,
 p_document_hash text,p_external_issuer text,p_external_registration text
) returns text language sql security invoker set search_path='' as $$
 select lc_private.register_consultation_document(
   p_company,p_request,p_requirement,p_object,p_document_hash,p_external_issuer,p_external_registration)
$$;

create function public.municipal_review_consultation_document(
 p_company uuid,p_request uuid,p_object uuid,p_key uuid,p_decision text,
 p_reason text,p_verification_method text,p_complement uuid default null
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.review_consultation_document(
   p_company,p_request,p_object,p_key,p_decision,p_reason,p_verification_method,p_complement)
$$;

revoke all on function lc_private.register_consultation_document(uuid,uuid,uuid,uuid,text,text,text),
 lc_private.review_consultation_document(uuid,uuid,uuid,uuid,text,text,text,uuid),
 public.municipal_register_consultation_document(uuid,uuid,uuid,uuid,text,text,text),
 public.municipal_review_consultation_document(uuid,uuid,uuid,uuid,text,text,text,uuid)
 from public,anon,authenticated,service_role;
grant execute on function lc_private.register_consultation_document(uuid,uuid,uuid,uuid,text,text,text),
 lc_private.review_consultation_document(uuid,uuid,uuid,uuid,text,text,text,uuid),
 public.municipal_register_consultation_document(uuid,uuid,uuid,uuid,text,text,text),
 public.municipal_review_consultation_document(uuid,uuid,uuid,uuid,text,text,text,uuid)
 to authenticated;
