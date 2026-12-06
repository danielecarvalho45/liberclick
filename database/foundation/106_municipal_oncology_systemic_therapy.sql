-- 106: document hormone therapy and immunotherapy within the shared oncology workflow.
alter table lc_private.care_procedure_catalog
 add column oncology_systemic_therapy_kind text,
 add constraint oncology_systemic_therapy_kind_check check (
  oncology_systemic_therapy_kind is null or (
   oncology_systemic_therapy_kind in ('hormone_therapy','immunotherapy')
   and is_oncology_therapeutic and not is_oncology_chemotherapy
   and not is_oncology_radiotherapy and not is_oncology_surgery)
 );

alter table lc_private.municipal_oncology_case_events
 add column systemic_plan_id uuid,
 add column systemic_diagnosis_id uuid,
 add column systemic_therapy_kind text,
 add column systemic_execution_id uuid,
 drop constraint municipal_oncology_investigation_fields_check,
 drop constraint municipal_oncology_case_event_kind_check,
 add constraint municipal_oncology_case_event_kind_check check(event_kind in (
  'registration_review','navigation_contact','care_coordination','closure',
  'suspicion_recorded','diagnostic_evidence_added','diagnostic_exam_requested','diagnostic_report_recorded',
  'biopsy_requested','biopsy_execution_recorded','diagnostic_pending_opened','diagnostic_pending_resolved',
  'diagnostic_referral','diagnosis_confirmed','deadline_opened','deadline_completed','diagnostic_classification_recorded','clinical_stage_recorded',
  'navigation_assignment','navigation_release','navigation_task_opened','navigation_task_resolved','navigation_task_cancelled','treatment_started',
  'chemotherapy_order_linked','chemotherapy_session_recorded',
  'radiotherapy_order_linked','radiotherapy_fraction_recorded',
  'surgery_order_linked','surgery_execution_recorded',
  'systemic_order_linked','systemic_execution_recorded','systemic_followup_recorded')),
 add constraint municipal_oncology_investigation_fields_check check (
  (event_kind='suspicion_recorded')=(suspicion_origin is not null)
  and (suspicion_origin is null or suspicion_origin in ('clinical','screening'))
  and (screening_referral_id is not null)=coalesce(suspicion_origin='screening',false)
  and (event_kind in ('suspicion_recorded','diagnostic_evidence_added','diagnosis_confirmed',
     'diagnostic_classification_recorded','clinical_stage_recorded','treatment_started','chemotherapy_session_recorded','radiotherapy_fraction_recorded','surgery_execution_recorded','systemic_execution_recorded','systemic_followup_recorded'))=(clinical_entry_id is not null)
  and num_nonnulls(lab_item_id,imaging_item_id)=case when event_kind='diagnostic_exam_requested' then 1 else 0 end
  and num_nonnulls(lab_validated_report_id,imaging_validated_report_id)=case when event_kind='diagnostic_report_recorded' then 1 else 0 end
  and (care_order_id is not null)=(event_kind in ('biopsy_requested','chemotherapy_order_linked','radiotherapy_order_linked','surgery_order_linked','systemic_order_linked'))
  and (care_execution_id is not null)=(event_kind in ('biopsy_execution_recorded','treatment_started'))
  and (regulation_id is not null)=(event_kind='diagnostic_referral')
  and (event_kind not in ('diagnostic_report_recorded','biopsy_execution_recorded','diagnostic_pending_resolved',
                         'diagnosis_confirmed','chemotherapy_session_recorded','radiotherapy_fraction_recorded','surgery_execution_recorded','systemic_execution_recorded','systemic_followup_recorded') or related_event_id is not null)
  and (related_event_id is null or event_kind in ('diagnostic_report_recorded','biopsy_execution_recorded',
     'diagnostic_pending_opened','diagnostic_pending_resolved','diagnosis_confirmed','chemotherapy_session_recorded','radiotherapy_fraction_recorded','surgery_execution_recorded','systemic_execution_recorded','systemic_followup_recorded'))
 ),

 add constraint oncology_systemic_plan_fk foreign key(systemic_plan_id)
  references lc_private.clinical_therapy_plans(id),
 add constraint oncology_systemic_diagnosis_fk foreign key(company_id,systemic_diagnosis_id)
  references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_systemic_execution_fk foreign key(systemic_execution_id)
  references lc_private.care_executions(id),
 add constraint oncology_systemic_fields_check check (
  num_nonnulls(systemic_plan_id,systemic_diagnosis_id,systemic_therapy_kind)
   = case when event_kind='systemic_order_linked' then 3 else 0 end
  and (systemic_therapy_kind is null or systemic_therapy_kind in ('hormone_therapy','immunotherapy'))
  and (systemic_execution_id is not null)=(event_kind='systemic_execution_recorded')
  and (event_kind not in ('systemic_execution_recorded','systemic_followup_recorded') or encounter_id is not null)
 );
create unique index oncology_systemic_order_idx
 on lc_private.municipal_oncology_case_events(care_order_id) where event_kind='systemic_order_linked';
create unique index oncology_systemic_execution_idx
 on lc_private.municipal_oncology_case_events(systemic_execution_id) where systemic_execution_id is not null;
create unique index oncology_systemic_followup_note_idx
 on lc_private.municipal_oncology_case_events(company_id,related_event_id,clinical_entry_id)
 where event_kind='systemic_followup_recorded';
create index oncology_systemic_plan_idx
 on lc_private.municipal_oncology_case_events(systemic_plan_id) where systemic_plan_id is not null;
create index oncology_systemic_diagnosis_idx
 on lc_private.municipal_oncology_case_events(company_id,systemic_diagnosis_id) where systemic_diagnosis_id is not null;

create or replace function lc_private.guard_oncology_chemotherapy()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 modality text;
 order_kind text;
begin
 case new.event_kind
  when 'chemotherapy_order_linked','chemotherapy_session_recorded' then modality:='chemotherapy';
  when 'radiotherapy_order_linked','radiotherapy_fraction_recorded' then modality:='radiotherapy';
  when 'surgery_order_linked','surgery_execution_recorded' then modality:='surgery';
  when 'systemic_order_linked','systemic_execution_recorded','systemic_followup_recorded' then modality:='systemic';
  else return new;
 end case;
 order_kind:=modality||'_order_linked';
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology % documentation requires read committed',modality using errcode='25001';
 end if;
 if new.event_kind=order_kind then
  if not exists (
   select from lc_private.care_orders o
   join lc_private.care_procedure_catalog p on (p.company_id,p.id)=(o.company_id,o.procedure_id)
   join lc_private.clinical_therapy_plans plan on (plan.company_id,plan.branch_id,plan.patient_id)=
    (o.company_id,o.branch_id,o.patient_id)
   join lc_private.municipal_oncology_current_assessments d on (d.company_id,d.branch_id,d.patient_id)=
    (o.company_id,o.branch_id,o.patient_id)
   where (o.company_id,o.branch_id,o.patient_id,o.id,plan.id,d.case_id,d.id)=
     (new.company_id,new.branch_id,new.patient_id,new.care_order_id,coalesce(new.chemotherapy_plan_id,new.radiotherapy_plan_id,new.surgery_plan_id,new.systemic_plan_id),new.case_id,
      coalesce(new.chemotherapy_diagnosis_id,new.radiotherapy_diagnosis_id,new.surgery_diagnosis_id,new.systemic_diagnosis_id))
    and o.status<>'cancelled' and p.active and plan.status='active'
    and (case modality when 'chemotherapy' then p.is_oncology_chemotherapy
         when 'radiotherapy' then p.is_oncology_radiotherapy
         when 'surgery' then p.is_oncology_surgery else p.oncology_systemic_therapy_kind=new.systemic_therapy_kind end)
    and d.event_kind='diagnostic_classification_recorded'
    and plan.created_at<=o.ordered_at and o.ordered_at<=new.event_at and d.event_at<=o.ordered_at
   for share of o,p,plan
  ) then raise exception '% order requires a scoped active plan, categorized procedure and current diagnosis',modality using errcode='23514'; end if;
 elsif new.event_kind='systemic_followup_recorded' then
  -- The prior guards verify same-case chronology and the note's encounter membership.
  if not exists (
   select from lc_private.municipal_oncology_case_events linked
   join lc_private.clinical_record_entries note on note.id=new.clinical_entry_id
   where (linked.company_id,linked.branch_id,linked.patient_id,linked.case_id,linked.id)=
    (new.company_id,new.branch_id,new.patient_id,new.case_id,new.related_event_id)
    and linked.event_kind=order_kind and linked.event_at<=new.event_at
    and note.entry_type='progress' and note.author_staff_id=new.staff_id and note.category_id=new.category_id
  ) then raise exception 'systemic follow-up requires a linked order and matching clinical evidence' using errcode='23514'; end if;
 else
  if not exists (
   select from lc_private.municipal_oncology_case_events linked
   join lc_private.care_executions x on (x.company_id,x.branch_id,x.patient_id,x.order_id)=
    (linked.company_id,linked.branch_id,linked.patient_id,linked.care_order_id)
   join lc_private.care_contexts ctx on (ctx.company_id,ctx.branch_id,ctx.patient_id,ctx.id)=
    (x.company_id,x.branch_id,x.patient_id,x.context_id)
   join lc_private.care_orders o on (o.company_id,o.id)=(linked.company_id,linked.care_order_id)
   left join lc_private.clinical_encounters enc on enc.id=ctx.encounter_id
   left join lc_private.hospital_admissions adm on adm.id=ctx.admission_id
   join lc_private.clinical_record_entries note on note.id=new.clinical_entry_id
   where (linked.company_id,linked.branch_id,linked.patient_id,linked.case_id,linked.id,x.id)=
     (new.company_id,new.branch_id,new.patient_id,new.case_id,new.related_event_id,
      coalesce(new.chemotherapy_execution_id,new.radiotherapy_execution_id,new.surgery_execution_id,new.systemic_execution_id))
    and linked.event_kind=order_kind and linked.event_at<=new.event_at
    and x.performed_at between o.ordered_at and new.event_at
    and x.recorded_at<=new.recorded_at
    and ((ctx.encounter_id=new.encounter_id and x.performed_at between enc.started_at and enc.ended_at)
     or (modality='surgery' and new.encounter_id is null and ctx.admission_id is not null
         and x.performed_at>=adm.admitted_at and (adm.ended_at is null or x.performed_at<=adm.ended_at)
         and exists (select from lc_private.care_progress_entries progress
                     where (progress.company_id,progress.branch_id,progress.patient_id,progress.context_id,progress.entry_id)=
                      (x.company_id,x.branch_id,x.patient_id,ctx.id,new.clinical_entry_id))))
    and note.entry_type='progress' and note.author_staff_id=new.staff_id and note.category_id=new.category_id
    and note.clinical_at>=x.performed_at
   for share of x,o
  ) then raise exception '% session requires execution of the linked order and matching clinical evidence',modality using errcode='23514'; end if;
 end if;
 return new;
end
$$;
create view lc_private.municipal_oncology_systemic_therapy_status
with (security_invoker=true,security_barrier=true) as
select e.company_id,e.branch_id,e.case_id,e.id as order_event_id,e.care_order_id,e.systemic_plan_id,e.systemic_therapy_kind,
 o.status as order_status,s.id as latest_execution_event_id,s.execution_id as latest_execution_id,
 s.performed_at as latest_performed_at,s.outcome as latest_outcome,
 followup.id as latest_followup_event_id,followup.event_at as latest_followup_at,
 case when diagnosis.id is null or p.oncology_systemic_therapy_kind is distinct from e.systemic_therapy_kind
       or s.evidence_review or followup.evidence_review then 'evidence_review_required'
      when s.id is not null then 'execution_documented'
      when o.status='cancelled' then 'order_cancelled'
      when followup.id is not null then 'followup_documented'
      else 'awaiting_documentation' end as documentation_status
from lc_private.municipal_oncology_case_events e
join lc_private.care_orders o on o.id=e.care_order_id
join lc_private.care_procedure_catalog p on (p.company_id,p.id)=(o.company_id,o.procedure_id)
left join lc_private.municipal_oncology_current_assessments diagnosis
 on (diagnosis.company_id,diagnosis.id)=(e.company_id,e.systemic_diagnosis_id)
left join lateral (
 select event.id,x.id as execution_id,x.performed_at,x.outcome,
  (x.id is null or ctx.encounter_id is distinct from event.encounter_id
   or exists(select from lc_private.clinical_record_entries revision where revision.previous_entry_id=event.clinical_entry_id)
   or not exists(select from lc_private.clinical_encounter_entries note
                 where (note.entry_id,note.encounter_id)=(event.clinical_entry_id,event.encounter_id))) as evidence_review
 from lc_private.municipal_oncology_case_events event
 left join lc_private.care_executions x on (x.company_id,x.branch_id,x.patient_id,x.order_id,x.id)=
  (e.company_id,e.branch_id,e.patient_id,e.care_order_id,event.systemic_execution_id)
 left join lc_private.care_contexts ctx on ctx.id=x.context_id
 where (event.company_id,event.related_event_id)=(e.company_id,e.id) and event.event_kind='systemic_execution_recorded'
 order by event.event_no desc limit 1
) s on true
left join lateral (
 select event.id,event.event_at,
  (exists(select from lc_private.clinical_record_entries revision where revision.previous_entry_id=event.clinical_entry_id)
   or not exists(select from lc_private.clinical_encounter_entries note
                 where (note.entry_id,note.encounter_id)=(event.clinical_entry_id,event.encounter_id))) as evidence_review
 from lc_private.municipal_oncology_case_events event
 where (event.company_id,event.related_event_id)=(e.company_id,e.id) and event.event_kind='systemic_followup_recorded'
 order by event.event_no desc limit 1
) followup on true
where e.event_kind='systemic_order_linked';
revoke all on lc_private.municipal_oncology_systemic_therapy_status from public,anon,authenticated,service_role;
