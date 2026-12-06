-- 088: evidence-linked oncology intake in the existing regulation queue.
alter table lc_private.municipal_regulation_queue_entries
 add column oncology_milestone_id uuid,
 add constraint oncology_queue_milestone_fk foreign key(company_id,oncology_milestone_id)
  references lc_private.municipal_oncology_case_events(company_id,id);
create index oncology_queue_milestone_idx
 on lc_private.municipal_regulation_queue_entries(company_id,oncology_milestone_id)
 where oncology_milestone_id is not null;

create function lc_private.guard_oncology_queue_enrollment()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 request lc_private.municipal_regulation_requests%rowtype;
 milestone lc_private.municipal_oncology_case_events%rowtype;
 oncology_case lc_private.municipal_oncology_cases%rowtype;
begin
 select * into request from lc_private.municipal_regulation_requests r
 where (r.company_id,r.id)=(new.company_id,new.request_id);
 if request.oncology_designation_id is null then
  if new.oncology_milestone_id is null then return new; end if;
  raise exception 'oncology queue requires a designated request' using errcode='23514';
 end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology queue enrollment requires read committed' using errcode='25001';
 end if;

 select * into milestone from lc_private.municipal_oncology_case_events e
 where (e.company_id,e.branch_id,e.id)=(new.company_id,request.requesting_branch_id,new.oncology_milestone_id)
   and e.event_kind in ('suspicion_recorded','diagnosis_confirmed')
   and e.event_at<=new.enrolled_at and e.recorded_at<=new.enrolled_at;
 if milestone.id is null then
  raise exception 'oncology queue requires a scoped clinical milestone' using errcode='23514';
 end if;
 select * into oncology_case from lc_private.municipal_oncology_cases c
 where (c.company_id,c.id,c.branch_id,c.patient_id,c.citizen_id)=
       (new.company_id,milestone.case_id,request.requesting_branch_id,milestone.patient_id,request.citizen_id)
 for share;
 if oncology_case.id is null or not (
  oncology_case.regulation_id is not distinct from request.id or exists (
   select from lc_private.municipal_oncology_case_events e
   where (e.company_id,e.case_id,e.regulation_id)=(new.company_id,oncology_case.id,request.id)
    and e.event_kind='diagnostic_referral' and e.event_at<=new.enrolled_at
    and e.recorded_at<=new.enrolled_at
  )
 ) then raise exception 'oncology queue request is not linked to the case' using errcode='23514'; end if;
 if exists (
  select from lc_private.municipal_oncology_case_events e
  where (e.company_id,e.case_id)=(new.company_id,oncology_case.id)
    and (e.event_kind='closure' or (milestone.event_kind='suspicion_recorded'
         and e.event_kind='diagnosis_confirmed'))
 ) then raise exception 'oncology queue milestone is obsolete or case is closed' using errcode='23514'; end if;

 perform 1 from lc_private.municipal_oncology_center_designations d
 join lc_private.municipal_regulation_centers c on (c.company_id,c.id,c.branch_id)=(d.company_id,d.center_id,d.branch_id)
 join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(d.company_id,d.branch_id)
 where (d.company_id,d.id,d.center_id,d.branch_id)=
       (new.company_id,request.oncology_designation_id,request.center_id,request.requesting_branch_id)
   and c.active and u.active and d.revoked_at is null
   and d.effective_validity @> new.enrolled_at and new.enrolled_at<=clock_timestamp()
   and d.effective_validity @> clock_timestamp()
 for share of d,c,u;
 if not found or not lc_private.clinical_documentation_actor_active(new.company_id,request.requesting_branch_id,new.enrolled_by) then
  raise exception 'oncology queue requires an effective central and active actor in the same unit' using errcode='23514';
 end if;
 return new;
end
$$;

create function lc_private.guard_oncology_queue_withdrawal()
returns trigger language plpgsql security invoker set search_path='' as $$
declare unit_id uuid;
begin
 select r.requesting_branch_id into unit_id from lc_private.municipal_regulation_queue_entries q
 join lc_private.municipal_regulation_requests r on (r.company_id,r.id)=(q.company_id,q.request_id)
 where (q.company_id,q.id)=(new.company_id,new.entry_id) and q.oncology_milestone_id is not null;
 if unit_id is null then return new; end if;
 if new.reason_code='transferred' or new.withdrawn_at>clock_timestamp()
  or not lc_private.clinical_documentation_actor_active(new.company_id,unit_id,new.actor_staff_id) then
  raise exception 'oncology queue withdrawal requires a same-unit administrative action' using errcode='23514';
 end if;
 return new;
end
$$;

create trigger zz_oncology_queue_enrollment_guard before insert
 on lc_private.municipal_regulation_queue_entries for each row execute function lc_private.guard_oncology_queue_enrollment();
create trigger zz_oncology_queue_withdrawal_guard before insert
 on lc_private.municipal_regulation_queue_withdrawals for each row execute function lc_private.guard_oncology_queue_withdrawal();
revoke all on function lc_private.guard_oncology_queue_enrollment(),lc_private.guard_oncology_queue_withdrawal()
 from public,anon,authenticated,service_role;

-- A later explicit diagnosis changes the clinical phase displayed, without a second enrollment.
create view lc_private.municipal_oncology_regulation_queue with
 (security_invoker=true,security_barrier=true) as
select q.company_id,r.center_id,r.requesting_branch_id as branch_id,r.oncology_designation_id,
 q.id as entry_id,q.demand_id,q.request_id,q.classification_id,m.case_id,m.id as enrollment_milestone_id,
 q.enrolled_at,
 case when m.event_kind='diagnosis_confirmed' then 'confirmed_diagnosis' else 'suspicion' end as enrolled_phase,
 case when confirmed.id is not null then 'confirmed_diagnosis' else 'suspicion' end as current_phase,
 confirmed.event_at as confirmed_at,
 case when w.entry_id is not null then 'withdrawn'
      when closure.id is not null then 'case_closed'
      when central.status<>'effective' then 'central_unavailable'
      else 'waiting' end as status,
 w.withdrawn_at,w.reason_code as withdrawal_reason
from lc_private.municipal_regulation_queue_entries q
join lc_private.municipal_regulation_requests r on (r.company_id,r.id)=(q.company_id,q.request_id)
join lc_private.municipal_oncology_case_events m on (m.company_id,m.id)=(q.company_id,q.oncology_milestone_id)
join lc_private.municipal_oncology_regulation_centers_status central
 on (central.company_id,central.designation_id)=(r.company_id,r.oncology_designation_id)
left join lc_private.municipal_regulation_queue_withdrawals w on (w.company_id,w.entry_id)=(q.company_id,q.id)
left join lc_private.municipal_oncology_case_events confirmed
 on (confirmed.company_id,confirmed.case_id)=(m.company_id,m.case_id) and confirmed.event_kind='diagnosis_confirmed'
left join lc_private.municipal_oncology_case_events closure
 on (closure.company_id,closure.case_id)=(m.company_id,m.case_id) and closure.event_kind='closure';
revoke all on lc_private.municipal_oncology_regulation_queue from public,anon,authenticated,service_role;
