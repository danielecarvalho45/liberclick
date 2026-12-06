-- 097: current operational alerts derived from existing regulatory records.
-- No notification delivery, statutory deadline, acknowledgment, or duplicate stored state.
create view lc_private.municipal_oncology_regulation_alerts
with (security_invoker=true,security_barrier=true) as
with queue as (
 select company_id,branch_id,center_id,case_id,request_id,entry_id,oncology_designation_id,status
 from lc_private.municipal_oncology_regulation_queue
 where status in ('waiting','central_unavailable')
), active_cases as (
 select distinct company_id,branch_id,center_id,case_id
 from queue where status='waiting'
)
select distinct q.company_id,q.branch_id,q.center_id,q.case_id,
 'central_unavailable'::text as alert_code,'designation'::text as subject_kind,
 q.oncology_designation_id as subject_id,q.status as source_state,null::date as due_on
from queue q
where q.status='central_unavailable'

union all
select distinct q.company_id,q.branch_id,q.center_id,q.case_id,
 'priority_assessment_pending','request',q.request_id,p.priority_status,null::date
from queue q
join lc_private.municipal_oncology_prioritized_queue p on (p.company_id,p.entry_id)=(q.company_id,q.entry_id)
where q.status='waiting' and p.priority_status='pending_human_classification'

union all
select distinct q.company_id,q.branch_id,q.center_id,q.case_id,
 case d.diagnostic_status when 'overdue' then 'diagnostic_deadline_overdue' else 'diagnostic_deadline_due_today' end,
 'diagnostic_deadline',d.diagnostic_deadline_id,d.diagnostic_status,d.diagnostic_due_on
from queue q
join lc_private.municipal_oncology_regulation_deadline_status d on (d.company_id,d.entry_id)=(q.company_id,q.entry_id)
where d.diagnostic_status in ('due_today','overdue')

union all
select c.company_id,c.branch_id,c.center_id,c.case_id,
 'treatment_evidence_review','treatment_start',t.treatment_start_event_id,t.treatment_start_status,null::date
from active_cases c
join lc_private.municipal_oncology_treatment_start_status t on (t.company_id,t.branch_id,t.case_id)=
 (c.company_id,c.branch_id,c.case_id)
where t.treatment_start_status='evidence_review_required'

union all
select q.company_id,q.branch_id,q.center_id,q.case_id,
 'external_reference_unavailable','external_reference',r.reference_event_id,'ineligible',null::date
from queue q
join lc_private.municipal_oncology_external_regulation_references r on (r.company_id,r.entry_id)=(q.company_id,q.entry_id)
where q.status='waiting' and r.provider_route_currently_eligible is false

union all
select q.company_id,q.branch_id,q.center_id,q.case_id,
 'apac_item_review','apac_item_link',a.item_link_id,a.authorization_status,null::date
from queue q
join lc_private.municipal_oncology_apac_status a on (a.company_id,a.entry_id)=(q.company_id,q.entry_id)
where q.status='waiting'
 and a.authorization_status in ('diagnosis_review_required','ambiguous_decision','revoked','denied','expired','item_not_authorized')
 and not exists (select from lc_private.municipal_sus_authorization_item_links later
                 where (later.company_id,later.predecessor_item_link_id)=(a.company_id,a.item_link_id));

comment on view lc_private.municipal_oncology_regulation_alerts is
 'Current private operational signals for oncology regulation. Derived from canonical records without scheduling or delivery.';
revoke all on lc_private.municipal_oncology_regulation_alerts from public,anon,authenticated,service_role;
