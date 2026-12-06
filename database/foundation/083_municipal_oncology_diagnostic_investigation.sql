-- 083: clinical investigation recorded in the existing oncology case history.
-- Clinical classification is declared in local catalog data, never inferred from codes or free text.
alter table lc_private.care_procedure_catalog
 add column is_biopsy boolean not null default false;

alter table lc_private.municipal_oncology_case_events
 add column event_no bigint,
 add column suspicion_origin text,
 add column clinical_entry_id uuid references lc_private.clinical_record_entries(id),
 add column screening_referral_id uuid,
 add column related_event_id uuid,
 add column lab_item_id uuid references lc_private.lab_request_items(id),
 add column imaging_item_id uuid references lc_private.imaging_request_items(id),
 add column lab_validated_report_id uuid references lc_private.lab_report_validations(report_id),
 add column imaging_validated_report_id uuid references lc_private.imaging_report_validations(report_id),
 add column care_order_id uuid references lc_private.care_orders(id),
 add column care_execution_id uuid references lc_private.care_executions(id),
 add column regulation_id uuid,
 drop constraint municipal_oncology_case_events_event_kind_check,
 add constraint municipal_oncology_case_event_kind_check check(event_kind in (
  'registration_review','navigation_contact','care_coordination','closure',
  'suspicion_recorded','diagnostic_evidence_added','diagnostic_exam_requested','diagnostic_report_recorded',
  'biopsy_requested','biopsy_execution_recorded','diagnostic_pending_opened','diagnostic_pending_resolved',
  'diagnostic_referral','diagnosis_confirmed')),
 add constraint municipal_oncology_investigation_related_fk foreign key(company_id,related_event_id)
  references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint municipal_oncology_investigation_screening_fk foreign key(company_id,screening_referral_id)
  references lc_private.municipal_oncology_screening_events(company_id,id),
 add constraint municipal_oncology_investigation_regulation_fk foreign key(company_id,regulation_id)
  references lc_private.municipal_regulation_requests(company_id,id),
 add constraint municipal_oncology_investigation_fields_check check (
  (event_kind='suspicion_recorded')=(suspicion_origin is not null)
  and (suspicion_origin is null or suspicion_origin in ('clinical','screening'))
  and (screening_referral_id is not null)=coalesce(suspicion_origin='screening',false)
  and (event_kind in ('suspicion_recorded','diagnostic_evidence_added','diagnosis_confirmed'))=(clinical_entry_id is not null)
  and num_nonnulls(lab_item_id,imaging_item_id)=case when event_kind='diagnostic_exam_requested' then 1 else 0 end
  and num_nonnulls(lab_validated_report_id,imaging_validated_report_id)=case when event_kind='diagnostic_report_recorded' then 1 else 0 end
  and (care_order_id is not null)=(event_kind='biopsy_requested')
  and (care_execution_id is not null)=(event_kind='biopsy_execution_recorded')
  and (regulation_id is not null)=(event_kind='diagnostic_referral')
  and (event_kind not in ('diagnostic_report_recorded','biopsy_execution_recorded','diagnostic_pending_resolved',
                         'diagnosis_confirmed') or related_event_id is not null)
  and (related_event_id is null or event_kind in ('diagnostic_report_recorded','biopsy_execution_recorded',
     'diagnostic_pending_opened','diagnostic_pending_resolved','diagnosis_confirmed'))
 );

create unique index municipal_oncology_event_order_idx
 on lc_private.municipal_oncology_case_events(company_id,case_id,event_no) where event_no is not null;
create unique index municipal_oncology_suspicion_idx
 on lc_private.municipal_oncology_case_events(company_id,case_id) where event_kind='suspicion_recorded';
create unique index municipal_oncology_confirmation_idx
 on lc_private.municipal_oncology_case_events(company_id,case_id) where event_kind='diagnosis_confirmed';
create unique index municipal_oncology_pending_resolution_idx
 on lc_private.municipal_oncology_case_events(company_id,related_event_id) where event_kind='diagnostic_pending_resolved';
create unique index municipal_oncology_case_lab_item_idx
 on lc_private.municipal_oncology_case_events(lab_item_id,company_id,case_id) where lab_item_id is not null;
create unique index municipal_oncology_case_imaging_item_idx
 on lc_private.municipal_oncology_case_events(imaging_item_id,company_id,case_id) where imaging_item_id is not null;
create unique index municipal_oncology_case_biopsy_order_idx
 on lc_private.municipal_oncology_case_events(care_order_id,company_id,case_id) where care_order_id is not null;
create unique index municipal_oncology_case_biopsy_execution_idx
 on lc_private.municipal_oncology_case_events(care_execution_id,company_id,case_id) where care_execution_id is not null;

create index municipal_oncology_related_event_idx
 on lc_private.municipal_oncology_case_events(company_id,related_event_id) where related_event_id is not null;
create index municipal_oncology_screening_referral_idx
 on lc_private.municipal_oncology_case_events(company_id,screening_referral_id) where screening_referral_id is not null;
create index municipal_oncology_referral_regulation_idx
 on lc_private.municipal_oncology_case_events(company_id,regulation_id) where regulation_id is not null;
create index municipal_oncology_clinical_entry_idx
 on lc_private.municipal_oncology_case_events(clinical_entry_id) where clinical_entry_id is not null;
create unique index municipal_oncology_case_lab_report_idx
 on lc_private.municipal_oncology_case_events(lab_validated_report_id,company_id,case_id)
 where lab_validated_report_id is not null;
create unique index municipal_oncology_case_imaging_report_idx
 on lc_private.municipal_oncology_case_events(imaging_validated_report_id,company_id,case_id)
 where imaging_validated_report_id is not null;

-- Report validity is checked against the requested item, origin scope and event time.
create function lc_private.oncology_report_matches(
 p_company uuid,p_branch uuid,p_patient uuid,p_lab_item uuid,p_image_item uuid,
 p_lab_report uuid,p_image_report uuid,p_requested timestamptz,p_at timestamptz
) returns boolean language sql stable security invoker set search_path='' as $$
 select case
 when p_lab_item is not null then exists (
  select from lc_private.lab_reports r
  join lc_private.lab_report_validations v on v.report_id=r.id
  where (r.company_id,r.branch_id,r.patient_id,r.item_id,r.id)=
        (p_company,p_branch,p_patient,p_lab_item,p_lab_report)
   and r.created_at>=p_requested and v.validated_at between r.created_at and p_at
   and not exists (
    select from lc_private.lab_reports newer
    join lc_private.lab_report_validations nv on nv.report_id=newer.id
    where newer.item_id=r.item_id and newer.version>r.version and nv.validated_at between newer.created_at and p_at
   )
 )
 when p_image_item is not null then exists (
  select from lc_private.imaging_reports r
  join lc_private.imaging_report_validations v on v.report_id=r.id
  join lc_private.imaging_acquisitions a on a.id=r.acquisition_id
  where (r.company_id,r.branch_id,r.patient_id,r.item_id,r.id)=
        (p_company,p_branch,p_patient,p_image_item,p_image_report)
   and a.performed_at between p_requested and r.created_at and v.validated_at between r.created_at and p_at
   and not exists (
    select from lc_private.imaging_reports newer
    join lc_private.imaging_report_validations nv on nv.report_id=newer.id
    where newer.acquisition_id=r.acquisition_id and newer.version>r.version
     and nv.validated_at between newer.created_at and p_at
   )
 )
 else false end
$$;

create function lc_private.guard_municipal_oncology_investigation()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 c lc_private.municipal_oncology_cases%rowtype;
 previous lc_private.municipal_oncology_case_events%rowtype;
 source_request lc_private.municipal_oncology_case_events%rowtype;
 evidence lc_private.clinical_record_entries%rowtype;
begin
 -- The 081 trigger acquires the case lock first. A sequence conflict also rejects stale snapshots.
 select coalesce(max(e.event_no),0)+1 into new.event_no
 from lc_private.municipal_oncology_case_events e
 where (e.company_id,e.case_id)=(new.company_id,new.case_id) and e.event_no is not null;
 if new.event_kind in ('registration_review','navigation_contact','care_coordination','closure') then return new; end if;
 new.recorded_at:=clock_timestamp();
 select * into c from lc_private.municipal_oncology_cases
 where (company_id,id,branch_id,patient_id)=(new.company_id,new.case_id,new.branch_id,new.patient_id);
 if c.id is null or new.event_at>new.recorded_at then
  raise exception 'invalid oncology investigation time or case' using errcode='23514';
 end if;

 if new.clinical_entry_id is not null then
  select * into evidence from lc_private.clinical_record_entries e
  where (e.company_id,e.branch_id,e.patient_id,e.id)=(c.company_id,c.branch_id,c.patient_id,new.clinical_entry_id)
   and e.clinical_at<=new.event_at and e.recorded_at<=new.recorded_at;
  if evidence.id is null or exists (
   select from lc_private.clinical_record_entries r where r.previous_entry_id=evidence.id
  ) then raise exception 'invalid or superseded oncology clinical evidence' using errcode='23514'; end if;
  if new.encounter_id is not null and not exists (
    select from lc_private.clinical_encounter_entries x
    where (x.company_id,x.branch_id,x.patient_id,x.encounter_id,x.entry_id)=
          (c.company_id,c.branch_id,c.patient_id,new.encounter_id,evidence.id)
  ) then raise exception 'oncology evidence does not belong to the encounter' using errcode='23514'; end if;
 end if;

 if new.event_kind='suspicion_recorded' then
  if new.suspicion_origin='screening' and not exists (
   select from lc_private.municipal_oncology_screening_events e
   join lc_private.municipal_oncology_screening_cases s on (s.company_id,s.id)=(e.company_id,e.case_id)
   where (e.company_id,e.branch_id,e.patient_id,e.id,e.oncology_case_id,s.citizen_id)=
         (c.company_id,c.branch_id,c.patient_id,new.screening_referral_id,c.id,c.citizen_id)
     and e.event_kind='investigation_referred' and e.cycle_id is not null and e.review_id is not null
     and e.event_at<=new.event_at
  ) then raise exception 'invalid screening origin for oncology investigation' using errcode='23514'; end if;
  return new;
 end if;

 if not exists (
  select from lc_private.municipal_oncology_case_events e
  where (e.company_id,e.case_id)=(c.company_id,c.id) and e.event_kind='suspicion_recorded'
   and e.event_at<=new.event_at
 ) then raise exception 'record the oncology suspicion before investigation events' using errcode='23514'; end if;

 if new.related_event_id is not null then
  select * into previous from lc_private.municipal_oncology_case_events e
  where (e.company_id,e.case_id,e.id)=(c.company_id,c.id,new.related_event_id)
   and e.event_at<=new.event_at;
  if previous.id is null then raise exception 'invalid oncology investigation predecessor' using errcode='23514'; end if;
 end if;

 if new.event_kind='diagnostic_exam_requested' then
  if new.lab_item_id is not null and not exists (
   select from lc_private.lab_request_items i join lc_private.lab_requests r on r.id=i.request_id
   where (i.company_id,i.branch_id,i.patient_id,i.id)=(c.company_id,c.branch_id,c.patient_id,new.lab_item_id)
    and r.requested_at<=new.event_at
  ) or new.imaging_item_id is not null and not exists (
   select from lc_private.imaging_request_items i join lc_private.imaging_requests r on r.id=i.request_id
   where (i.company_id,i.branch_id,i.patient_id,i.id)=(c.company_id,c.branch_id,c.patient_id,new.imaging_item_id)
    and r.requested_at<=new.event_at
  ) then raise exception 'invalid oncology diagnostic request item' using errcode='23514'; end if;
 elsif new.event_kind='diagnostic_report_recorded' then
  if previous.event_kind is distinct from 'diagnostic_exam_requested' or not lc_private.oncology_report_matches(
   c.company_id,c.branch_id,c.patient_id,previous.lab_item_id,previous.imaging_item_id,
   new.lab_validated_report_id,new.imaging_validated_report_id,previous.event_at,new.event_at
  ) then raise exception 'validated oncology report does not match the request' using errcode='23514'; end if;
 elsif new.event_kind='biopsy_requested' then
  if not exists (
   select from lc_private.care_orders o join lc_private.care_procedure_catalog p
    on (p.company_id,p.id)=(o.company_id,o.procedure_id)
   where (o.company_id,o.branch_id,o.patient_id,o.id)=(c.company_id,c.branch_id,c.patient_id,new.care_order_id)
    and p.is_biopsy and o.ordered_at<=new.event_at and o.status<>'cancelled'
  ) then raise exception 'invalid or unclassified biopsy order' using errcode='23514'; end if;
 elsif new.event_kind='biopsy_execution_recorded' then
  if previous.event_kind is distinct from 'biopsy_requested' or not exists (
   select from lc_private.care_executions e
   where (e.company_id,e.branch_id,e.patient_id,e.order_id,e.id)=
         (c.company_id,c.branch_id,c.patient_id,previous.care_order_id,new.care_execution_id)
    and e.performed_at between previous.event_at and new.event_at
  ) then raise exception 'biopsy execution does not match the order' using errcode='23514'; end if;
 elsif new.event_kind='diagnostic_pending_opened' then
  if previous.id is not null and previous.event_kind not in ('diagnostic_exam_requested','biopsy_requested') then
   raise exception 'invalid task for diagnostic pending item' using errcode='23514';
  end if;
 elsif new.event_kind='diagnostic_pending_resolved' then
  if previous.event_kind is distinct from 'diagnostic_pending_opened' then
   raise exception 'diagnostic resolution must reference an open pending item' using errcode='23514';
  end if;
 elsif new.event_kind='diagnostic_referral' then
  if not exists (
   select from lc_private.municipal_regulation_requests r join lc_private.municipal_regulation_centers x
     on (x.company_id,x.id)=(r.company_id,r.center_id)
   where (r.company_id,r.id,r.citizen_id,r.requesting_branch_id,x.branch_id)=
         (c.company_id,new.regulation_id,c.citizen_id,c.branch_id,c.branch_id)
     and r.modality='oncology' and x.active and r.requested_at<=new.event_at
  ) then raise exception 'invalid or inter-unit oncology referral' using errcode='23514'; end if;
 elsif new.event_kind='diagnosis_confirmed' then
  select * into source_request from lc_private.municipal_oncology_case_events
  where (company_id,case_id,id)=(c.company_id,c.id,previous.related_event_id);
  if evidence.entry_type is distinct from 'condition' or previous.event_kind is distinct from 'diagnostic_report_recorded'
   or not lc_private.oncology_report_matches(c.company_id,c.branch_id,c.patient_id,
    source_request.lab_item_id,source_request.imaging_item_id,previous.lab_validated_report_id,
    previous.imaging_validated_report_id,source_request.event_at,new.event_at)
  then raise exception 'confirmation requires an explicit clinical condition and current diagnostic evidence' using errcode='23514'; end if;
 end if;
 return new;
end
$$;

-- The alphabetical trigger order preserves the checks and the case lock from 081.
create trigger zz_municipal_oncology_investigation_guard before insert
 on lc_private.municipal_oncology_case_events for each row
 execute function lc_private.guard_municipal_oncology_investigation();
revoke all on function lc_private.oncology_report_matches(uuid,uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz),
 lc_private.guard_municipal_oncology_investigation() from public,anon,authenticated,service_role;
