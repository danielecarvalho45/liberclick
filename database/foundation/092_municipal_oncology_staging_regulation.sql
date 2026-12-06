-- 092: explicit staging exam demands and the current clinical stage in the existing queue.
alter table lc_private.municipal_regulation_demand_items
 add column oncology_staging_exam_event_id uuid,
 add constraint oncology_staging_demand_event_fk foreign key(company_id,oncology_staging_exam_event_id)
 references lc_private.municipal_oncology_case_events(company_id,id);
create unique index oncology_staging_demand_event_idx
 on lc_private.municipal_regulation_demand_items(company_id,oncology_staging_exam_event_id)
 where oncology_staging_exam_event_id is not null;

create function lc_private.guard_oncology_staging_demand()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.oncology_staging_exam_event_id is null then return new; end if;
 if new.quantity<>1 or not exists (
  select from lc_private.municipal_regulation_requests r
  join lc_private.municipal_oncology_case_events exam on
   (exam.company_id,exam.id,exam.branch_id)=(r.company_id,new.oncology_staging_exam_event_id,r.requesting_branch_id)
  join lc_private.municipal_oncology_cases c on (c.company_id,c.id,c.branch_id,c.patient_id,c.citizen_id)=
   (exam.company_id,exam.case_id,exam.branch_id,exam.patient_id,r.citizen_id)
  join lc_private.municipal_oncology_case_events diagnosis on
   (diagnosis.company_id,diagnosis.case_id)=(c.company_id,c.id) and diagnosis.event_kind='diagnosis_confirmed'
  left join lc_private.lab_request_items lab on lab.id=exam.lab_item_id
  left join lc_private.imaging_request_items img on img.id=exam.imaging_item_id
  where (r.company_id,r.id)=(new.company_id,new.request_id)
   and r.oncology_designation_id is not null
   and exam.event_kind='diagnostic_exam_requested'
   and greatest(diagnosis.event_at,diagnosis.recorded_at,exam.event_at,exam.recorded_at)<=new.recorded_at
   and ((new.demand_kind='laboratory' and lab.test_id=new.lab_test_id)
     or (new.demand_kind='imaging' and (img.modality_id,img.exam_id)=(new.imaging_modality_id,new.imaging_exam_id)))
   and (c.regulation_id=r.id or exists (
    select from lc_private.municipal_oncology_case_events referral
    where (referral.company_id,referral.case_id,referral.regulation_id)=(c.company_id,c.id,r.id)
     and referral.event_kind='diagnostic_referral'
     and greatest(referral.event_at,referral.recorded_at)<=new.recorded_at))
 ) then raise exception 'staging demand requires a matching exam, confirmed diagnosis and scoped referral' using errcode='23514'; end if;
 return new;
end
$$;
create trigger z_oncology_staging_demand_guard before insert on lc_private.municipal_regulation_demand_items
 for each row execute function lc_private.guard_oncology_staging_demand();

create function lc_private.guard_oncology_staging_queue()
returns trigger language plpgsql security invoker set search_path='' as $$
declare exam_id uuid;
begin
 select d.oncology_staging_exam_event_id into exam_id from lc_private.municipal_regulation_demand_items d
 where (d.company_id,d.id,d.request_id)=(new.company_id,new.demand_id,new.request_id);
 if exam_id is not null and not exists (
  select from lc_private.municipal_oncology_case_events exam
  join lc_private.municipal_oncology_case_events m on
   (m.company_id,m.case_id,m.branch_id,m.patient_id)=(exam.company_id,exam.case_id,exam.branch_id,exam.patient_id)
  where (exam.company_id,exam.id,m.id)=(new.company_id,exam_id,new.oncology_milestone_id)
   and m.event_kind='diagnosis_confirmed'
 ) then raise exception 'staging queue requires confirmed diagnosis of the same case' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zzzz_oncology_staging_queue_guard before insert on lc_private.municipal_regulation_queue_entries
 for each row execute function lc_private.guard_oncology_staging_queue();
revoke all on function lc_private.guard_oncology_staging_demand(),lc_private.guard_oncology_staging_queue()
 from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_staging_queue
with (security_invoker=true,security_barrier=true) as
select q.company_id,q.branch_id,q.case_id,q.request_id,q.entry_id,q.status as queue_status,
 exam.id as staging_exam_event_id, report.id as current_report_event_id,
 diagnosis.id as current_diagnostic_classification_id, stage.id as current_stage_id,
 stage.staging_system,stage.staging_edition,stage.stage_group,
 case when stage.id is not null then 'stage_documented'
      when diagnosis.id is not null then 'awaiting_stage'
      else 'awaiting_diagnostic_classification' end as staging_status
from lc_private.municipal_oncology_regulation_queue q
join lc_private.municipal_regulation_demand_items d on (d.company_id,d.id,d.request_id)=
 (q.company_id,q.demand_id,q.request_id)
join lc_private.municipal_oncology_case_events exam on (exam.company_id,exam.id,exam.case_id)=
 (d.company_id,d.oncology_staging_exam_event_id,q.case_id)
left join lc_private.municipal_oncology_current_assessments diagnosis on
 (diagnosis.company_id,diagnosis.case_id,diagnosis.assessment_anchor_id)=(q.company_id,q.case_id,q.enrollment_milestone_id)
 and diagnosis.event_kind='diagnostic_classification_recorded'
left join lc_private.municipal_oncology_current_assessments stage on
 (stage.company_id,stage.case_id,stage.assessment_anchor_id)=(q.company_id,q.case_id,diagnosis.id)
 and stage.event_kind='clinical_stage_recorded'
left join lateral (
 select e.id from lc_private.municipal_oncology_case_events e
 where (e.company_id,e.case_id,e.related_event_id)=(exam.company_id,exam.case_id,exam.id)
  and e.event_kind='diagnostic_report_recorded'
  and lc_private.oncology_report_matches(exam.company_id,exam.branch_id,exam.patient_id,
   exam.lab_item_id,exam.imaging_item_id,e.lab_validated_report_id,e.imaging_validated_report_id,
   exam.event_at,statement_timestamp())
 order by e.event_no desc limit 1
) report on true;
revoke all on lc_private.municipal_oncology_staging_queue from public,anon,authenticated,service_role;
