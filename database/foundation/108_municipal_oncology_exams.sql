-- 108: document exam purpose and project validated results from the canonical sources.
alter table lc_private.municipal_oncology_case_events
 add column oncology_exam_purpose text,
 add column oncology_exam_diagnosis_id uuid,
 add constraint oncology_exam_purpose_fields_check check (
  (oncology_exam_purpose is null and oncology_exam_diagnosis_id is null)
  or (event_kind='diagnostic_exam_requested' and oncology_exam_purpose is not null
   and oncology_exam_purpose in ('diagnostic_workup','staging','treatment_monitoring','surveillance')
   and (oncology_exam_diagnosis_id is not null)=(oncology_exam_purpose<>'diagnostic_workup'))
 ),
 add constraint oncology_exam_diagnosis_fk foreign key(company_id,oncology_exam_diagnosis_id)
  references lc_private.municipal_oncology_case_events(company_id,id);
create index oncology_exam_diagnosis_idx
 on lc_private.municipal_oncology_case_events(company_id,oncology_exam_diagnosis_id)
 where oncology_exam_diagnosis_id is not null;

create function lc_private.guard_oncology_exam_purpose()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.oncology_exam_diagnosis_id is not null and not exists (
  select from lc_private.municipal_oncology_current_assessments d
  join lc_private.municipal_oncology_case_events source on (source.company_id,source.id)=(d.company_id,d.id)
  where (d.company_id,d.branch_id,d.patient_id,d.case_id,d.id)=
   (new.company_id,new.branch_id,new.patient_id,new.case_id,new.oncology_exam_diagnosis_id)
   and d.event_kind='diagnostic_classification_recorded' and d.event_at<=new.event_at
   and source.recorded_at<=new.recorded_at
 ) then raise exception 'post-diagnosis oncology exam requires a current classification in the same case' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zzzzzzz_oncology_exam_purpose_guard before insert
 on lc_private.municipal_oncology_case_events for each row execute function lc_private.guard_oncology_exam_purpose();
revoke all on function lc_private.guard_oncology_exam_purpose() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_exam_status
with (security_invoker=true,security_barrier=true) as
select e.company_id,e.branch_id,e.case_id,e.id as exam_event_id,e.oncology_exam_purpose,
       e.event_at as exam_linked_at,
       case when e.lab_item_id is not null then 'laboratory' else 'imaging' end as exam_kind,
       coalesce(e.lab_item_id,e.imaging_item_id) as request_item_id,
       e.oncology_exam_diagnosis_id,
       (e.oncology_exam_diagnosis_id is not null and diagnosis.id is null) as diagnosis_review_required,
       reports.linked_count as current_reports_linked,
       reports.unlinked_count as current_reports_unlinked,
       pending.open_count as open_diagnostic_items,
       case when reports.unlinked_count>0 then 'validated_report_pending_link'
            when reports.linked_count>0 then 'current_report_linked'
            when exists(select from lc_private.municipal_oncology_case_events h
             where (h.company_id,h.related_event_id)=(e.company_id,e.id)
              and h.event_kind='diagnostic_report_recorded') then 'linked_report_review_required'
            else 'awaiting_qualifying_report' end as report_status
from lc_private.municipal_oncology_case_events e
left join lc_private.municipal_oncology_current_assessments diagnosis on
 (diagnosis.company_id,diagnosis.id)=(e.company_id,e.oncology_exam_diagnosis_id)
cross join lateral (
 select count(*) filter(where candidate.linked) as linked_count,
        count(*) filter(where not candidate.linked) as unlinked_count
 from (
  select exists(select from lc_private.municipal_oncology_case_events h
   where (h.company_id,h.related_event_id,h.lab_validated_report_id)=(e.company_id,e.id,v.report_id)
    and h.event_kind='diagnostic_report_recorded') as linked
  from lc_private.lab_report_validations v
  where (v.company_id,v.branch_id,v.patient_id,v.item_id)=(e.company_id,e.branch_id,e.patient_id,e.lab_item_id)
   and lc_private.oncology_report_matches(e.company_id,e.branch_id,e.patient_id,e.lab_item_id,null,
    v.report_id,null,e.event_at,statement_timestamp())
  union all
  select exists(select from lc_private.municipal_oncology_case_events h
   where (h.company_id,h.related_event_id,h.imaging_validated_report_id)=(e.company_id,e.id,v.report_id)
    and h.event_kind='diagnostic_report_recorded') as linked
  from lc_private.imaging_report_validations v
  where (v.company_id,v.branch_id,v.patient_id,v.item_id)=(e.company_id,e.branch_id,e.patient_id,e.imaging_item_id)
   and lc_private.oncology_report_matches(e.company_id,e.branch_id,e.patient_id,null,e.imaging_item_id,
    null,v.report_id,e.event_at,statement_timestamp())
 ) candidate
) reports
cross join lateral (
 select count(*) as open_count from lc_private.municipal_oncology_case_events item
 where (item.company_id,item.related_event_id)=(e.company_id,e.id) and item.event_kind='diagnostic_pending_opened'
   and not exists(select from lc_private.municipal_oncology_case_events resolution
    where (resolution.company_id,resolution.related_event_id)=(item.company_id,item.id)
     and resolution.event_kind='diagnostic_pending_resolved')
) pending
where e.event_kind='diagnostic_exam_requested';
revoke all on lc_private.municipal_oncology_exam_status from public,anon,authenticated,service_role;
