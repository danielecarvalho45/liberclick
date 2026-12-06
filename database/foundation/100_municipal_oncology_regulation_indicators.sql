-- 100: live operational counts, scoped by company, unit and optionally central.
create function lc_private.municipal_oncology_regulation_indicators(
 p_company uuid,p_branch uuid,p_center uuid default null)
returns table(metric_code text,counted_unit text,metric_count bigint,observed_at timestamptz)
language sql stable security invoker set search_path='' as $$
with scope as (
 select u.company_id,u.branch_id
 from lc_private.municipal_health_units u
 where (u.company_id,u.branch_id)=(p_company,p_branch)
   and (p_center is null or exists (
    select from lc_private.municipal_regulation_centers c
    where (c.company_id,c.branch_id,c.id)=(u.company_id,u.branch_id,p_center)))
), queue as (
 select q.* from scope s
 join lc_private.municipal_oncology_regulation_queue q using(company_id,branch_id)
 where p_center is null or q.center_id=p_center
), active_cases as (
 select distinct company_id,branch_id,case_id from queue where status in ('waiting','central_unavailable')
), queue_counts as (
 select count(*) as all_entries,
        count(*) filter(where status='waiting' and current_phase='suspicion') as waiting_suspicion,
        count(*) filter(where status='waiting' and current_phase='confirmed_diagnosis') as waiting_confirmed,
        count(*) filter(where status='central_unavailable') as central_unavailable,
        count(*) filter(where status='withdrawn') as withdrawn,
        count(*) filter(where status='case_closed') as case_closed
 from queue
), treatment_counts as (
 select count(*) filter(where t.treatment_start_status='awaiting_documented_start') as awaiting_start,
        count(*) filter(where t.treatment_start_status='start_documented') as started,
        count(*) filter(where t.treatment_start_status='evidence_review_required') as evidence_review
 from active_cases c
 join lc_private.municipal_oncology_treatment_start_status t using(company_id,branch_id,case_id)
), task_counts as (
 select count(*) as open_tasks,count(*) filter(where t.current_navigator_staff_id is null) as unassigned_tasks
 from queue q
 join lc_private.municipal_oncology_regulation_navigation_tasks t on (t.company_id,t.entry_id)=(q.company_id,q.entry_id)
 where q.status in ('waiting','central_unavailable') and t.navigation_task_status='open'
), alerts as (
 select distinct a.case_id,a.alert_code,a.subject_kind,a.subject_id
 from scope s
 join lc_private.municipal_oncology_regulation_alerts a using(company_id,branch_id)
 where p_center is null or a.center_id=p_center
), alert_counts as (
 select count(*) as all_alerts,
        count(distinct subject_id) filter(where alert_code='priority_assessment_pending') as pending_priority,
        count(distinct subject_id) filter(where alert_code='diagnostic_deadline_due_today') as diagnostic_due_today,
        count(distinct subject_id) filter(where alert_code='diagnostic_deadline_overdue') as diagnostic_overdue,
        count(distinct subject_id) filter(where alert_code='external_reference_unavailable') as external_unavailable,
        count(distinct subject_id) filter(where alert_code='apac_item_review') as apac_review
 from alerts
), registration_counts as (
 select count(*) as registered from scope s
 join lc_private.municipal_regulation_requests r on
  (r.company_id,r.requesting_branch_id)=(s.company_id,s.branch_id)
 where r.modality='oncology' and r.oncology_designation_id is not null
   and (p_center is null or r.center_id=p_center)
)
select metric.code,metric.unit,metric.quantity,statement_timestamp()
from scope
cross join queue_counts q
cross join treatment_counts t
cross join task_counts n
cross join alert_counts a
cross join registration_counts r
cross join lateral (values
 ('requests_registered','request',r.registered),
 ('queue_entries_registered','queue_entry',q.all_entries),
 ('queue_waiting_suspicion','queue_entry',q.waiting_suspicion),
 ('queue_waiting_confirmed','queue_entry',q.waiting_confirmed),
 ('queue_central_unavailable','queue_entry',q.central_unavailable),
 ('queue_withdrawn','queue_entry',q.withdrawn),
 ('queue_case_closed','queue_entry',q.case_closed),
 ('active_queue_cases','case',(select count(*) from active_cases)),
 ('priority_assessment_pending','request',a.pending_priority),
 ('diagnostic_deadline_due_today','diagnostic_deadline',a.diagnostic_due_today),
 ('diagnostic_deadline_overdue','diagnostic_deadline',a.diagnostic_overdue),
 ('active_cases_awaiting_treatment_start','case',t.awaiting_start),
 ('active_cases_treatment_start_documented','case',t.started),
 ('active_cases_treatment_evidence_review','case',t.evidence_review),
 ('external_references_unavailable','external_reference',a.external_unavailable),
 ('apac_items_for_review','apac_item_link',a.apac_review),
 ('active_queue_navigation_tasks_open','navigation_task',n.open_tasks),
 ('active_queue_navigation_tasks_unassigned','navigation_task',n.unassigned_tasks),
 ('active_operational_alerts','alert',a.all_alerts)
) metric(code,unit,quantity)
order by metric.code;
$$;

comment on function lc_private.municipal_oncology_regulation_indicators(uuid,uuid,uuid) is
 'Private live operational counts. Active includes waiting and central-unavailable entries. Case and alert counts are distinct within the selected scope and are not additive across centers. No statutory compliance measure.';
revoke all on function lc_private.municipal_oncology_regulation_indicators(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;
