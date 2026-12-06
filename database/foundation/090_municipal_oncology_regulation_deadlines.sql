-- 090: expose the existing case deadline to the oncology queue without restarting its clock.
-- A suspicion-based operational deadline is not a statutory compliance determination.
create view lc_private.municipal_oncology_regulation_deadline_status
with (security_invoker=true, security_barrier=true) as
select q.company_id,q.branch_id,q.center_id,q.case_id,q.request_id,q.entry_id,
       q.current_phase,q.status as queue_status,q.confirmed_at,
       d.deadline_id as diagnostic_deadline_id,d.rule_id as diagnostic_rule_id,
       d.started_at as diagnostic_started_at,d.due_on as diagnostic_due_on,
       d.completed_at as diagnostic_completed_at,
       coalesce(d.status,'not_registered') as diagnostic_status,
       case when q.confirmed_at is null then 'awaiting_confirmed_diagnosis'
            else 'awaiting_first_treatment_workflow' end as first_treatment_status
from lc_private.municipal_oncology_regulation_queue q
left join lc_private.municipal_oncology_case_events suspicion
  on (suspicion.company_id,suspicion.case_id,suspicion.branch_id) =
     (q.company_id,q.case_id,q.branch_id)
 and suspicion.event_kind='suspicion_recorded'
left join lc_private.municipal_oncology_case_events opened
  on (opened.company_id,opened.deadline_anchor_id)=(suspicion.company_id,suspicion.id)
 and opened.event_kind='deadline_opened'
left join lc_private.municipal_oncology_deadline_status d
  on (d.company_id,d.branch_id,d.case_id,d.deadline_id) =
     (q.company_id,q.branch_id,q.case_id,opened.id)
 and d.milestone_kind='diagnostic_workup';

comment on view lc_private.municipal_oncology_regulation_deadline_status is
 'Projects the 084 operational diagnostic deadline in the 088 queue, independently of priority and queue status. No statutory deadline is inferred.';
revoke all on lc_private.municipal_oncology_regulation_deadline_status from public,anon,authenticated,service_role;
