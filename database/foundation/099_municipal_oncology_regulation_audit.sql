-- 099: private scoped metadata timeline over the existing municipal audit and oncology history.
create function lc_private.municipal_oncology_regulation_audit_timeline(
 p_company uuid,p_branch uuid,p_request uuid,p_as_of timestamptz)
returns table(source_kind text,source_id uuid,event_kind text,actor_staff_id uuid,event_at timestamptz,
              event_scope text,case_id uuid,queue_entry_id uuid)
language sql stable security invoker set search_path='' as $$
with target as (
 select r.company_id,r.requesting_branch_id as branch_id,r.id,r.citizen_id,r.oncology_designation_id
 from lc_private.municipal_regulation_requests r
 where (r.company_id,r.requesting_branch_id,r.id)=(p_company,p_branch,p_request)
   and r.modality='oncology' and r.oncology_designation_id is not null
   and r.requested_at<=p_as_of
), queues as (
 select q.company_id,q.id,q.enrolled_at,m.case_id
 from target r
 join lc_private.municipal_regulation_queue_entries q on (q.company_id,q.request_id)=(r.company_id,r.id)
 join lc_private.municipal_oncology_case_events m on (m.company_id,m.branch_id,m.id)=
  (q.company_id,r.branch_id,q.oncology_milestone_id)
 where q.enrolled_at<=p_as_of
), linked_cases as (
 select r.company_id,r.branch_id,c.id as case_id
 from target r
 join lc_private.municipal_oncology_cases c on (c.company_id,c.branch_id,c.citizen_id)=
  (r.company_id,r.branch_id,r.citizen_id)
 where greatest(c.opened_at,c.recorded_at)<=p_as_of
   and (c.regulation_id=r.id or exists (
    select from lc_private.municipal_oncology_case_events e
    where (e.company_id,e.case_id,e.regulation_id)=(c.company_id,c.id,r.id)
     and e.event_kind='diagnostic_referral' and greatest(e.event_at,e.recorded_at)<=p_as_of
   ) or exists (select from queues q where (q.company_id,q.case_id)=(c.company_id,c.id)))
), tasks as (
 select e.company_id,e.id,e.case_id,q.id as queue_id,e.event_at,e.recorded_at,e.staff_id
 from queues q
 join lc_private.municipal_oncology_case_events e on (e.company_id,e.case_id,e.navigation_regulation_queue_id)=
  (q.company_id,q.case_id,q.id)
 where e.event_kind='navigation_task_opened' and greatest(e.event_at,e.recorded_at)<=p_as_of
)
select t.source_kind,t.source_id,t.event_kind,t.actor_staff_id,t.event_at,t.event_scope,t.case_id,t.queue_entry_id
from (
 select m.source_kind,m.source_id,
        case m.source_kind when 'deadline' then 'registered'
         when 'booking_discrepancy' then 'recorded' else m.event_kind end,
        m.actor_staff_id,m.event_at,
        'request'::text as event_scope,null::uuid as case_id,null::uuid as queue_entry_id
 from target r
 cross join lateral lc_private.municipal_regulation_audit_timeline(r.company_id,r.id,p_as_of) m
 where m.source_kind<>'queue'
 union all
 select 'queue',q.id,'enrolled',entry.enrolled_by,q.enrolled_at,'queue_entry',q.case_id,q.id
 from queues q
 join lc_private.municipal_regulation_queue_entries entry on (entry.company_id,entry.id)=(q.company_id,q.id)
 union all
 select 'queue',q.id,'withdrawn',w.actor_staff_id,w.withdrawn_at,'queue_entry',q.case_id,q.id
 from queues q
 join lc_private.municipal_regulation_queue_withdrawals w on (w.company_id,w.entry_id)=(q.company_id,q.id)
 union all
 select 'oncology_central',d.id,'designated',d.designated_by_staff_id,d.recorded_at,'central',null,null
 from target r join lc_private.municipal_oncology_center_designations d
  on (d.company_id,d.id)=(r.company_id,r.oncology_designation_id)
 union all
 select 'oncology_central',d.id,'revoked',d.revoked_by_staff_id,d.revoked_at,'central',null,null
 from target r join lc_private.municipal_oncology_center_designations d
  on (d.company_id,d.id)=(r.company_id,r.oncology_designation_id)
 where d.revoked_at is not null
 union all
 select 'oncology_case',e.id,e.event_kind,e.staff_id,e.event_at,'case_context',e.case_id,null
 from linked_cases c
 join lc_private.municipal_oncology_case_events e on (e.company_id,e.branch_id,e.case_id)=(c.company_id,c.branch_id,c.case_id)
 where e.recorded_at<=p_as_of
   and e.event_kind in ('suspicion_recorded','diagnosis_confirmed','diagnostic_classification_recorded',
     'clinical_stage_recorded','deadline_opened','deadline_completed','treatment_started','closure')
 union all
 select 'oncology_case',e.id,'diagnostic_referral',e.staff_id,e.event_at,'request',e.case_id,null
 from linked_cases c join target r using(company_id,branch_id)
 join lc_private.municipal_oncology_case_events e on (e.company_id,e.case_id,e.regulation_id)=
  (c.company_id,c.case_id,r.id)
 where e.event_kind='diagnostic_referral' and e.recorded_at<=p_as_of
 union all
 select 'oncology_reference',e.id,
        case when e.external_route_kind is null then 'local_selected' else 'external_selected' end,
        e.staff_id,e.event_at,'queue_entry',q.case_id,q.id
 from queues q
 join lc_private.municipal_oncology_case_events e on (e.company_id,e.case_id,e.regulation_reference_queue_id)=
  (q.company_id,q.case_id,q.id)
 where e.recorded_at<=p_as_of
 union all
 select 'oncology_navigation',a.id,'navigation_task_opened',a.staff_id,a.event_at,'queue_entry',a.case_id,a.queue_id
 from tasks a
 union all
 select 'oncology_navigation',e.id,e.event_kind,e.staff_id,e.event_at,'queue_entry',a.case_id,a.queue_id
 from tasks a
 join lc_private.municipal_oncology_case_events e on (e.company_id,e.case_id,e.navigation_task_id)=
  (a.company_id,a.case_id,a.id)
 where e.event_kind in ('navigation_task_resolved','navigation_task_cancelled') and e.recorded_at<=p_as_of
) t
where t.event_at<=p_as_of
order by t.event_at,t.source_kind,t.source_id,t.event_kind;
$$;

comment on function lc_private.municipal_oncology_regulation_audit_timeline(uuid,uuid,uuid,timestamptz) is
 'Private metadata timeline. Case context is not attribution to a request. Timestamp cutoff is not a historical database snapshot.';
revoke all on function lc_private.municipal_oncology_regulation_audit_timeline(uuid,uuid,uuid,timestamptz)
 from public,anon,authenticated,service_role;
