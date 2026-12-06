-- 085: explicit diagnostic classification and clinical staging in the existing case history.
-- The values are clinician-declared; the database does not infer a disease or stage.
alter table lc_private.municipal_oncology_case_events
 add column assessment_anchor_id uuid,
 add column previous_assessment_id uuid,
 add column diagnosis_version text,
 add column diagnosis_code text,
 add column staging_system text,
 add column staging_edition text,
 add column stage_group text,
 add column tnm_t text,
 add column tnm_n text,
 add column tnm_m text,
 drop constraint municipal_oncology_case_event_kind_check,
 drop constraint municipal_oncology_investigation_fields_check,
 add constraint municipal_oncology_case_event_kind_check check(event_kind in (
  'registration_review','navigation_contact','care_coordination','closure',
  'suspicion_recorded','diagnostic_evidence_added','diagnostic_exam_requested','diagnostic_report_recorded',
  'biopsy_requested','biopsy_execution_recorded','diagnostic_pending_opened','diagnostic_pending_resolved',
  'diagnostic_referral','diagnosis_confirmed','deadline_opened','deadline_completed','diagnostic_classification_recorded','clinical_stage_recorded')),
 add constraint municipal_oncology_investigation_fields_check check (
  (event_kind='suspicion_recorded')=(suspicion_origin is not null)
  and (suspicion_origin is null or suspicion_origin in ('clinical','screening'))
  and (screening_referral_id is not null)=coalesce(suspicion_origin='screening',false)
  and (event_kind in ('suspicion_recorded','diagnostic_evidence_added','diagnosis_confirmed',
     'diagnostic_classification_recorded','clinical_stage_recorded'))=(clinical_entry_id is not null)
  and num_nonnulls(lab_item_id,imaging_item_id)=case when event_kind='diagnostic_exam_requested' then 1 else 0 end
  and num_nonnulls(lab_validated_report_id,imaging_validated_report_id)=case when event_kind='diagnostic_report_recorded' then 1 else 0 end
  and (care_order_id is not null)=(event_kind='biopsy_requested')
  and (care_execution_id is not null)=(event_kind='biopsy_execution_recorded')
  and (regulation_id is not null)=(event_kind='diagnostic_referral')
  and (event_kind not in ('diagnostic_report_recorded','biopsy_execution_recorded','diagnostic_pending_resolved',
                         'diagnosis_confirmed') or related_event_id is not null)
  and (related_event_id is null or event_kind in ('diagnostic_report_recorded','biopsy_execution_recorded',
     'diagnostic_pending_opened','diagnostic_pending_resolved','diagnosis_confirmed'))
 ),
 add constraint oncology_assessment_anchor_fk foreign key(company_id,assessment_anchor_id)
   references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_assessment_previous_fk foreign key(company_id,previous_assessment_id)
   references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_assessment_diagnosis_fk foreign key(diagnosis_version,diagnosis_code)
   references lc_private.health_diagnosis_codes(version,code),
 add constraint oncology_assessment_fields_check check (
  (assessment_anchor_id is not null)=(event_kind in ('diagnostic_classification_recorded','clinical_stage_recorded'))
  and (previous_assessment_id is null or event_kind in ('diagnostic_classification_recorded','clinical_stage_recorded'))
  and num_nonnulls(diagnosis_version,diagnosis_code)=
      case when event_kind='diagnostic_classification_recorded' then 2 else 0 end
  and num_nonnulls(staging_system,staging_edition,stage_group)=
      case when event_kind='clinical_stage_recorded' then 3 else 0 end
  and (staging_system is null or (length(btrim(staging_system))>0 and length(btrim(staging_edition))>0
       and length(btrim(stage_group))>0))
  and (num_nonnulls(tnm_t,tnm_n,tnm_m)=0 or
       (staging_system is not distinct from 'TNM' and num_nonnulls(tnm_t,tnm_n,tnm_m)=3
        and length(btrim(tnm_t))>0 and length(btrim(tnm_n))>0 and length(btrim(tnm_m))>0))
 );

create unique index oncology_assessment_root_idx
 on lc_private.municipal_oncology_case_events(company_id,assessment_anchor_id)
 where assessment_anchor_id is not null and previous_assessment_id is null;
create unique index oncology_assessment_successor_idx
 on lc_private.municipal_oncology_case_events(company_id,previous_assessment_id)
 where previous_assessment_id is not null;
create index oncology_assessment_anchor_idx
 on lc_private.municipal_oncology_case_events(company_id,assessment_anchor_id)
 where assessment_anchor_id is not null;
create index oncology_assessment_diagnosis_idx
 on lc_private.municipal_oncology_case_events(diagnosis_version,diagnosis_code)
 where diagnosis_version is not null;

create function lc_private.guard_oncology_diagnosis_staging()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 anchor lc_private.municipal_oncology_case_events%rowtype;
 prior lc_private.municipal_oncology_case_events%rowtype;
 evidence lc_private.clinical_record_entries%rowtype;
begin
 if new.event_kind not in ('diagnostic_classification_recorded','clinical_stage_recorded') then return new; end if;
 -- Executed after 081's case lock and 083's scope, chronology, and clinical-evidence checks.
 select * into anchor from lc_private.municipal_oncology_case_events e
 where (e.company_id,e.case_id,e.branch_id,e.patient_id,e.id)=
       (new.company_id,new.case_id,new.branch_id,new.patient_id,new.assessment_anchor_id)
   and e.event_at<=new.event_at;
 if anchor.id is null then raise exception 'oncology assessment anchor outside this case and unit' using errcode='23514'; end if;

 select * into evidence from lc_private.clinical_record_entries e where e.id=new.clinical_entry_id;
 if evidence.id is null or (evidence.author_staff_id,evidence.category_id) is distinct from (new.staff_id,new.category_id) then
  raise exception 'oncology assessment requires clinical documentation by its author' using errcode='23514';
 end if;

 if new.event_kind='diagnostic_classification_recorded' then
  if anchor.event_kind<>'diagnosis_confirmed' or evidence.entry_type<>'condition' then
   raise exception 'diagnostic classification requires explicit confirmation and a condition entry' using errcode='23514';
  end if;
 else
  if anchor.event_kind<>'diagnostic_classification_recorded' or evidence.entry_type not in ('condition','progress') or exists (
    select from lc_private.municipal_oncology_case_events e
    where (e.company_id,e.previous_assessment_id)=(new.company_id,anchor.id)
  ) or exists (select from lc_private.clinical_record_entries e where e.previous_entry_id=anchor.clinical_entry_id) then raise exception 'clinical staging requires a current diagnostic classification' using errcode='23514'; end if;
 end if;

 if new.previous_assessment_id is not null then
  select * into prior from lc_private.municipal_oncology_case_events e
  where (e.company_id,e.case_id,e.branch_id,e.patient_id,e.id,e.event_kind,e.assessment_anchor_id)=
        (new.company_id,new.case_id,new.branch_id,new.patient_id,new.previous_assessment_id,
         new.event_kind,new.assessment_anchor_id)
   and e.event_at<=new.event_at;
  if prior.id is null or evidence.previous_entry_id is distinct from prior.clinical_entry_id then
   raise exception 'assessment revision must follow the clinical record correction' using errcode='23514';
  end if;
 end if;
 return new;
end
$$;

create trigger zzzzz_oncology_diagnosis_staging_guard before insert
 on lc_private.municipal_oncology_case_events for each row execute function lc_private.guard_oncology_diagnosis_staging();
revoke all on function lc_private.guard_oncology_diagnosis_staging() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_current_assessments with
 (security_invoker=true,security_barrier=true) as
select e.company_id,e.branch_id,e.case_id,e.patient_id,e.id,e.event_kind,e.event_at,e.assessment_anchor_id,
 e.clinical_entry_id,e.diagnosis_version,e.diagnosis_code,e.staging_system,e.staging_edition,e.stage_group,
 e.tnm_t,e.tnm_n,e.tnm_m
from lc_private.municipal_oncology_case_events e
join lc_private.clinical_record_entries source on source.id=e.clinical_entry_id
where e.event_kind in ('diagnostic_classification_recorded','clinical_stage_recorded')
 and not exists (select from lc_private.clinical_record_entries r where r.previous_entry_id=source.id)
 and not exists (
  select from lc_private.municipal_oncology_case_events r
  where (r.company_id,r.previous_assessment_id)=(e.company_id,e.id)
 )
 and (e.event_kind='diagnostic_classification_recorded' or exists (
  select from lc_private.municipal_oncology_case_events d
  where (d.company_id,d.id)=(e.company_id,e.assessment_anchor_id)
   and not exists (
    select from lc_private.municipal_oncology_case_events r
    where (r.company_id,r.previous_assessment_id)=(d.company_id,d.id)
   )
   and not exists (select from lc_private.clinical_record_entries r where r.previous_entry_id=d.clinical_entry_id)
 ));
revoke all on lc_private.municipal_oncology_current_assessments from public,anon,authenticated,service_role;
