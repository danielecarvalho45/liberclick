-- 096: a documented treatment-start milestone backed by performed care.
alter table lc_private.care_procedure_catalog
 add column is_oncology_therapeutic boolean not null default false,
 add constraint oncology_therapeutic_not_biopsy check(not (is_oncology_therapeutic and is_biopsy));

alter table lc_private.municipal_oncology_case_events
 add column treatment_diagnosis_assessment_id uuid,
 add column treatment_started_at timestamptz,
 drop constraint municipal_oncology_investigation_fields_check,
 drop constraint municipal_oncology_case_event_kind_check,
 add constraint municipal_oncology_case_event_kind_check check(event_kind in (
  'registration_review','navigation_contact','care_coordination','closure',
  'suspicion_recorded','diagnostic_evidence_added','diagnostic_exam_requested','diagnostic_report_recorded',
  'biopsy_requested','biopsy_execution_recorded','diagnostic_pending_opened','diagnostic_pending_resolved',
  'diagnostic_referral','diagnosis_confirmed','deadline_opened','deadline_completed','diagnostic_classification_recorded','clinical_stage_recorded',
  'navigation_assignment','navigation_release','navigation_task_opened','navigation_task_resolved','navigation_task_cancelled','treatment_started')),
 add constraint municipal_oncology_investigation_fields_check check (
  (event_kind='suspicion_recorded')=(suspicion_origin is not null)
  and (suspicion_origin is null or suspicion_origin in ('clinical','screening'))
  and (screening_referral_id is not null)=coalesce(suspicion_origin='screening',false)
  and (event_kind in ('suspicion_recorded','diagnostic_evidence_added','diagnosis_confirmed',
     'diagnostic_classification_recorded','clinical_stage_recorded','treatment_started'))=(clinical_entry_id is not null)
  and num_nonnulls(lab_item_id,imaging_item_id)=case when event_kind='diagnostic_exam_requested' then 1 else 0 end
  and num_nonnulls(lab_validated_report_id,imaging_validated_report_id)=case when event_kind='diagnostic_report_recorded' then 1 else 0 end
  and (care_order_id is not null)=(event_kind='biopsy_requested')
  and (care_execution_id is not null)=(event_kind in ('biopsy_execution_recorded','treatment_started'))
  and (regulation_id is not null)=(event_kind='diagnostic_referral')
  and (event_kind not in ('diagnostic_report_recorded','biopsy_execution_recorded','diagnostic_pending_resolved',
                         'diagnosis_confirmed') or related_event_id is not null)
  and (related_event_id is null or event_kind in ('diagnostic_report_recorded','biopsy_execution_recorded',
     'diagnostic_pending_opened','diagnostic_pending_resolved','diagnosis_confirmed'))
 ),
 add constraint oncology_treatment_diagnosis_fk foreign key(company_id,treatment_diagnosis_assessment_id)
 references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_treatment_start_fields_check check (
  (treatment_diagnosis_assessment_id is not null)=(event_kind='treatment_started')
  and (treatment_started_at is not null)=(event_kind='treatment_started')
  and (event_kind<>'treatment_started' or encounter_id is not null)
 );
create unique index oncology_treatment_start_case_idx
 on lc_private.municipal_oncology_case_events(company_id,case_id) where event_kind='treatment_started';
create unique index oncology_treatment_start_execution_idx
 on lc_private.municipal_oncology_case_events(care_execution_id) where event_kind='treatment_started';
create index oncology_treatment_diagnosis_idx
 on lc_private.municipal_oncology_case_events(company_id,treatment_diagnosis_assessment_id)
 where treatment_diagnosis_assessment_id is not null;

create function lc_private.guard_oncology_treatment_started()
returns trigger language plpgsql security invoker set search_path='' as $$
declare performed timestamptz;
begin
 if new.event_kind<>'treatment_started' then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology treatment start requires read committed' using errcode='25001';
 end if;

 -- Case chronology and the 082d clinical evidence checks run before this trigger.
 select x.performed_at into performed from lc_private.care_executions x
 join lc_private.care_orders o on (o.company_id,o.branch_id,o.patient_id,o.context_id,o.id)=
  (x.company_id,x.branch_id,x.patient_id,x.context_id,x.order_id)
 join lc_private.care_contexts context on (context.company_id,context.branch_id,context.patient_id,context.id)=
  (x.company_id,x.branch_id,x.patient_id,x.context_id)
 join lc_private.care_procedure_catalog p on (p.company_id,p.id)=(o.company_id,o.procedure_id)
 join lc_private.municipal_oncology_current_assessments d
  on (d.company_id,d.case_id,d.branch_id,d.patient_id,d.id)=
   (new.company_id,new.case_id,new.branch_id,new.patient_id,new.treatment_diagnosis_assessment_id)
 join lc_private.municipal_oncology_case_events confirmed on (confirmed.company_id,confirmed.id)=
  (d.company_id,d.assessment_anchor_id)
 join lc_private.clinical_record_entries note on note.id=new.clinical_entry_id
 join lc_private.clinical_encounters encounter on encounter.id=context.encounter_id
 where (x.company_id,x.branch_id,x.patient_id,x.id)=(new.company_id,new.branch_id,new.patient_id,new.care_execution_id)
   and context.encounter_id=new.encounter_id and x.outcome='performed'
   and p.is_oncology_therapeutic and o.status<>'cancelled' and o.ordered_at<=x.performed_at
   and d.event_kind='diagnostic_classification_recorded' and confirmed.event_kind='diagnosis_confirmed'
   and d.event_at<=new.event_at and x.performed_at between confirmed.event_at and new.event_at
   and x.performed_at between encounter.started_at and encounter.ended_at
   and x.recorded_at<=new.recorded_at and note.entry_type='progress'
   and note.author_staff_id=new.staff_id and note.category_id=new.category_id
   and note.clinical_at>=x.performed_at
 for share of x,o,p;
 if performed is null then
  raise exception 'oncology treatment start requires performed therapeutic care and matching clinical evidence' using errcode='23514';
 end if;
 new.treatment_started_at:=performed;
 return new;
end
$$;
create trigger zzzzz_oncology_treatment_started_guard before insert on lc_private.municipal_oncology_case_events
 for each row execute function lc_private.guard_oncology_treatment_started();
revoke all on function lc_private.guard_oncology_treatment_started() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_treatment_start_status
with (security_invoker=true,security_barrier=true) as
select c.company_id,c.branch_id,c.id as case_id,confirmed.event_at as confirmed_at,
 s.id as treatment_start_event_id,s.care_execution_id,s.treatment_started_at as recorded_started_at,
 case when confirmed.id is null then 'awaiting_confirmed_diagnosis'
      when s.id is null then 'awaiting_documented_start'
      when diagnosis.id is null or x.outcome is distinct from 'performed'
        or x.performed_at is distinct from s.treatment_started_at
        or context.encounter_id is distinct from s.encounter_id
        or o.status is not distinct from 'cancelled' or p.is_oncology_therapeutic is distinct from true
        or not exists (select from lc_private.clinical_encounter_entries link
                       where (link.entry_id,link.encounter_id)=(s.clinical_entry_id,s.encounter_id))
        or exists (select from lc_private.clinical_record_entries note where note.previous_entry_id=s.clinical_entry_id)
       then 'evidence_review_required'
      else 'start_documented' end as treatment_start_status
from lc_private.municipal_oncology_cases c
left join lc_private.municipal_oncology_case_events confirmed
 on (confirmed.company_id,confirmed.case_id)=(c.company_id,c.id) and confirmed.event_kind='diagnosis_confirmed'
left join lc_private.municipal_oncology_case_events s
 on (s.company_id,s.case_id)=(c.company_id,c.id) and s.event_kind='treatment_started'
left join lc_private.municipal_oncology_current_assessments diagnosis
 on (diagnosis.company_id,diagnosis.id)=(s.company_id,s.treatment_diagnosis_assessment_id)
left join lc_private.care_executions x on (x.company_id,x.branch_id,x.patient_id,x.id)=
 (s.company_id,s.branch_id,s.patient_id,s.care_execution_id)
left join lc_private.care_contexts context on (context.company_id,context.branch_id,context.patient_id,context.id)=
 (x.company_id,x.branch_id,x.patient_id,x.context_id)
left join lc_private.care_orders o on (o.company_id,o.branch_id,o.patient_id,o.context_id,o.id)=
 (x.company_id,x.branch_id,x.patient_id,x.context_id,x.order_id)
left join lc_private.care_procedure_catalog p on (p.company_id,p.id)=(o.company_id,o.procedure_id);
revoke all on lc_private.municipal_oncology_treatment_start_status from public,anon,authenticated,service_role;
