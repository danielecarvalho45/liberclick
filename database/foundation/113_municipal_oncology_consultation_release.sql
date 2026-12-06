-- Opt-in path for municipal consultations supported by request-level evidence.
create function lc_private.valid_consultation_document_rules(rules jsonb)
returns boolean language plpgsql immutable strict security invoker set search_path='' as $$
begin
 if jsonb_typeof(rules)<>'object' or rules='{}'::jsonb then return false; end if;
 return not exists (
  select from jsonb_each(rules) rule
  where length(btrim(rule.key))=0 or jsonb_typeof(rule.value)<>'string'
     or length(btrim(rule.value #>> '{}'))=0
 );
end
$$;
revoke all on function lc_private.valid_consultation_document_rules(jsonb) from public,anon,authenticated,service_role;

alter table lc_private.municipal_regulation_protocol_versions
 add column consultation_document_rules jsonb,
 add constraint municipal_consultation_document_rules_check check (
  consultation_document_rules is null or lc_private.valid_consultation_document_rules(consultation_document_rules));

alter table lc_private.municipal_regulation_requests
 alter column requesting_category_id drop not null,
 add column consultation_protocol_version_id uuid,
 add constraint municipal_regulation_consultation_scope check (
   case when consultation_protocol_version_id is null then requesting_category_id is not null
   else modality='oncology' and oncology_designation_id is null end
 ),
 add foreign key(company_id,consultation_protocol_version_id)
   references lc_private.municipal_regulation_protocol_versions(company_id,id);
create index municipal_consultation_protocol_idx
 on lc_private.municipal_regulation_requests(company_id,consultation_protocol_version_id)
 where consultation_protocol_version_id is not null;

alter table lc_private.municipal_regulation_classifications
 add column consultation_specialty_category_id uuid,
 add column consultation_specialty_id uuid,
 add constraint municipal_consultation_specialty_pair check (
  (consultation_specialty_category_id is null)=(consultation_specialty_id is null)),
 add foreign key(company_id,consultation_specialty_category_id,consultation_specialty_id)
   references lc_private.health_specialties(company_id,category_id,id);
create index municipal_consultation_class_specialty_idx
 on lc_private.municipal_regulation_classifications(company_id,consultation_specialty_category_id,consultation_specialty_id)
 where consultation_specialty_id is not null;

create function lc_private.guard_municipal_consultation_request()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if tg_op<>'INSERT' then
  if old.consultation_protocol_version_id is not null or
     (tg_op='UPDATE' and new.consultation_protocol_version_id is not null) then
   raise exception 'consultation request history is immutable' using errcode='23514';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
 end if;
 if new.consultation_protocol_version_id is null then return new; end if;
 if not lc_private.clinical_documentation_actor_active(
     new.company_id,new.requesting_branch_id,new.requesting_staff_id)
    or not exists (
     select from lc_private.municipal_regulation_protocol_versions version
     join lc_private.municipal_regulation_protocols protocol
       on (protocol.company_id,protocol.id)=(version.company_id,version.protocol_id)
     join lc_private.municipal_regulation_centers center
       on (center.company_id,center.id)=(protocol.company_id,protocol.center_id)
     join lc_private.municipal_health_units source
       on (source.company_id,source.branch_id)=(center.company_id,new.requesting_branch_id)
     where (version.company_id,version.id,protocol.center_id,protocol.modality)=
      (new.company_id,new.consultation_protocol_version_id,new.center_id,new.modality)
       and version.consultation_document_rules is not null
       and version.validity @> (new.requested_at at time zone 'America/Sao_Paulo')::date
       and center.active and source.active
    ) then raise exception 'request needs authorized unit and oncology protocol' using errcode='23514'; end if;
 return new;
end
$$;
create trigger municipal_consultation_request_guard before insert or update or delete
 on lc_private.municipal_regulation_requests for each row
 execute function lc_private.guard_municipal_consultation_request();

create function lc_private.municipal_consultation_documents_complete(p_company uuid,p_request uuid,p_version uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 with reviewed as (
  select requirement.required,
    coalesce(decision.event_kind='accepted' and object.id is not null,false) as accepted
  from lc_private.municipal_sus_document_requirements requirement
  left join lateral (
   select evidence.id,evidence.opaque_reference
   from lc_private.municipal_sus_document_evidence evidence
   where (evidence.company_id,evidence.requirement_id)=(requirement.company_id,requirement.id)
   order by evidence.version_no desc limit 1
  ) evidence on true
  left join lc_private.municipal_sus_document_events decision
   on (decision.company_id,decision.evidence_id)=(requirement.company_id,evidence.id)
  left join storage.objects object on object.bucket_id='municipal-consultation-documents'
   and object.name=lc_private.consultation_document_name(p_company,p_request,evidence.opaque_reference)
  where (requirement.company_id,requirement.consultation_request_id,requirement.consultation_protocol_version_id)=
    (p_company,p_request,p_version)
 )
 select coalesce(bool_or(accepted),false) and coalesce(bool_and(not required or accepted),false)
  and not exists (
   select from lc_private.municipal_regulation_protocol_versions version
   cross join lateral jsonb_each_text(version.consultation_document_rules) rule
   where (version.company_id,version.id)=(p_company,p_version)
     and not exists (
      select from lc_private.municipal_sus_document_requirements requirement
      where (requirement.company_id,requirement.consultation_request_id,
             requirement.consultation_protocol_version_id,requirement.document_code,requirement.rule_ref)=
            (p_company,p_request,p_version,rule.key,rule.value)
        and requirement.required
     )
  )
 from reviewed
$$;

create function lc_private.guard_municipal_consultation_classification()
returns trigger language plpgsql security invoker set search_path='' as $$
declare protocol_version uuid;
begin
 select consultation_protocol_version_id into protocol_version
 from lc_private.municipal_regulation_requests
 where (company_id,id)=(new.company_id,new.request_id) and consultation_protocol_version_id is not null for update;
 if protocol_version is null then
  if new.consultation_specialty_id is not null then
   raise exception 'consultation disposition outside consultation workflow' using errcode='23514';
  end if;
  return new;
 end if;
 if new.version_id<>protocol_version or new.oncology_milestone_id is not null then
  raise exception 'consultation classification requires its assigned protocol' using errcode='23514';
 end if;
 if new.consultation_specialty_id is not null and (
   not lc_private.municipal_consultation_documents_complete(new.company_id,new.request_id,protocol_version)
   or not exists (
    select from lc_private.health_specialties
    where (company_id,category_id,id)=(new.company_id,new.consultation_specialty_category_id,new.consultation_specialty_id)
      and active
   )
   or exists (
    select from lc_private.municipal_regulation_complement_requests complement
    where (complement.company_id,complement.request_id)=(new.company_id,new.request_id)
      and not exists (
       select from lc_private.municipal_regulation_complement_responses response
       where (response.company_id,response.complement_id)=(complement.company_id,complement.id)
      )
   )
 ) then raise exception 'consultation release requires current documents and open complements resolved' using errcode='23514'; end if;
 return new;
end
$$;
create trigger municipal_consultation_classification_guard before insert
 on lc_private.municipal_regulation_classifications for each row
 execute function lc_private.guard_municipal_consultation_classification();

create function lc_private.municipal_consultation_queue_released(
 p_company uuid,p_request uuid,p_demand uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select exists (
  select from lc_private.municipal_regulation_requests request
  join lc_private.municipal_regulation_classifications classification
    on (classification.company_id,classification.request_id)=(request.company_id,request.id)
  join lc_private.municipal_regulation_demand_items demand
    on (demand.company_id,demand.request_id)=(request.company_id,request.id)
  where (request.company_id,request.id,demand.id)=(p_company,p_request,p_demand)
    and request.consultation_protocol_version_id is not null and demand.demand_kind='consultation' and demand.quantity=1
    and (demand.specialty_category_id,demand.specialty_id)=
        (classification.consultation_specialty_category_id,classification.consultation_specialty_id)
    and not exists (
     select from lc_private.municipal_regulation_classifications newer
     where (newer.company_id,newer.supersedes_id)=(classification.company_id,classification.id)
    )
    and not exists (
     select from lc_private.municipal_regulation_complement_requests complement
     where (complement.company_id,complement.request_id)=(request.company_id,request.id)
       and complement.requested_at>=classification.classified_at
    )
    and lc_private.municipal_consultation_documents_complete(p_company,p_request,request.consultation_protocol_version_id)
 )
$$;

create function lc_private.guard_municipal_consultation_queue()
returns trigger language plpgsql security invoker set search_path='' as $$
declare protocol_version uuid;
begin
 select consultation_protocol_version_id into protocol_version
 from lc_private.municipal_regulation_requests
 where (company_id,id)=(new.company_id,new.request_id) and consultation_protocol_version_id is not null for update;
 if protocol_version is null then return new; end if;
 if not lc_private.municipal_consultation_queue_released(new.company_id,new.request_id,new.demand_id)
    or exists (
     select from lc_private.municipal_regulation_queue_entries entry
     where (entry.company_id,entry.request_id)=(new.company_id,new.request_id)
       and not exists (
        select from lc_private.municipal_regulation_queue_withdrawals withdrawal
        where (withdrawal.company_id,withdrawal.entry_id)=(entry.company_id,entry.id)
       )
    ) then raise exception 'consultation needs medical release and only one active queue entry' using errcode='23514'; end if;
 return new;
end
$$;
create trigger municipal_consultation_queue_guard before insert
 on lc_private.municipal_regulation_queue_entries for each row
 execute function lc_private.guard_municipal_consultation_queue();

create function lc_private.guard_municipal_consultation_booking()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 entry lc_private.municipal_regulation_queue_entries%rowtype;
 protocol_version uuid;
begin
 select * into entry from lc_private.municipal_regulation_queue_entries
 where (company_id,id)=(new.company_id,new.queue_entry_id);
 select consultation_protocol_version_id into protocol_version
 from lc_private.municipal_regulation_requests
 where (company_id,id)=(entry.company_id,entry.request_id) and consultation_protocol_version_id is not null for update;
 if protocol_version is null then return new; end if;
 if not lc_private.municipal_consultation_queue_released(entry.company_id,entry.request_id,entry.demand_id) then
  raise exception 'consultation booking needs current medical release' using errcode='23514';
 end if;
 if tg_table_name='municipal_contingency_reservations' then
  if not exists (
   select from lc_private.municipal_regulation_offers offer
   join lc_private.municipal_regulation_demand_items demand
     on (demand.company_id,demand.id)=(entry.company_id,entry.demand_id)
   where (offer.company_id,offer.id)=(new.company_id,new.offer_id)
     and (offer.specialty_category_id,offer.specialty_id)=(demand.specialty_category_id,demand.specialty_id)
  ) then raise exception 'appointment offer must match the released specialty' using errcode='23514'; end if;
 end if;
 return new;
end
$$;
create trigger aaa_municipal_consultation_portal_guard before insert
 on lc_private.municipal_portal_referrals for each row execute function lc_private.guard_municipal_consultation_booking();
create trigger aaa_municipal_consultation_reservation_guard before insert
 on lc_private.municipal_contingency_reservations for each row execute function lc_private.guard_municipal_consultation_booking();
create trigger aaa_municipal_consultation_confirmation_guard before insert
 on lc_private.municipal_booking_confirmations for each row execute function lc_private.guard_municipal_consultation_booking();

revoke all on function lc_private.guard_municipal_consultation_request(),
 lc_private.municipal_consultation_documents_complete(uuid,uuid,uuid),
 lc_private.guard_municipal_consultation_classification(),
 lc_private.municipal_consultation_queue_released(uuid,uuid,uuid),
 lc_private.guard_municipal_consultation_queue(),
 lc_private.guard_municipal_consultation_booking() from public,anon,authenticated,service_role;
