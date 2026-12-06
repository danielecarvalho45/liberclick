-- 089: human oncology priority using the existing approved protocol and classification history.
alter table lc_private.municipal_regulation_priority_criteria
 add column oncology_phase text check(oncology_phase in ('suspicion','confirmed_diagnosis'));
alter table lc_private.municipal_regulation_classifications
 add column oncology_milestone_id uuid,
 add constraint oncology_priority_milestone_fk foreign key(company_id,oncology_milestone_id)
  references lc_private.municipal_oncology_case_events(company_id,id);
create index oncology_priority_milestone_idx
 on lc_private.municipal_regulation_classifications(company_id,oncology_milestone_id)
 where oncology_milestone_id is not null;

create function lc_private.guard_oncology_priority_criterion()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.oncology_phase is not null and not exists (
  select from lc_private.municipal_regulation_protocol_versions v
  join lc_private.municipal_regulation_protocols p on (p.company_id,p.id)=(v.company_id,v.protocol_id)
  where (v.company_id,v.id)=(new.company_id,new.version_id) and p.modality='oncology'
 ) then raise exception 'oncology criterion requires an oncology protocol' using errcode='23514'; end if;
 return new;
end
$$;
create trigger oncology_priority_criterion_guard before insert
 on lc_private.municipal_regulation_priority_criteria for each row
 execute function lc_private.guard_oncology_priority_criterion();

create function lc_private.guard_oncology_priority_classification()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 criterion_phase text;
 request lc_private.municipal_regulation_requests%rowtype;
 milestone lc_private.municipal_oncology_case_events%rowtype;
 oncology_case lc_private.municipal_oncology_cases%rowtype;
 prior_milestone lc_private.municipal_oncology_case_events%rowtype;
 regulator_staff uuid;
begin
 -- Runs after 058 validates protocol, criterion, regulator, assignment, time and predecessor.
 select c.oncology_phase into criterion_phase from lc_private.municipal_regulation_priority_criteria c
 where (c.company_id,c.id,c.version_id)=(new.company_id,new.criterion_id,new.version_id);
 if new.supersedes_id is not null then
  select e.* into prior_milestone from lc_private.municipal_regulation_classifications p
  join lc_private.municipal_oncology_case_events e on (e.company_id,e.id)=(p.company_id,p.oncology_milestone_id)
  where (p.company_id,p.id)=(new.company_id,new.supersedes_id);
 end if;
 if criterion_phase is null and new.oncology_milestone_id is null and prior_milestone.id is null then
  return new;
 end if;
 if criterion_phase is null or new.oncology_milestone_id is null then
  raise exception 'oncology priority requires a phased criterion and a clinical milestone' using errcode='23514';
 end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology priority requires read committed' using errcode='25001';
 end if;

 select * into request from lc_private.municipal_regulation_requests r
 where (r.company_id,r.id)=(new.company_id,new.request_id);
 select * into milestone from lc_private.municipal_oncology_case_events e
 where (e.company_id,e.branch_id,e.id)=(new.company_id,request.requesting_branch_id,new.oncology_milestone_id)
   and e.event_kind=case when criterion_phase='suspicion' then 'suspicion_recorded' else 'diagnosis_confirmed' end
   and e.event_at<=new.classified_at and e.recorded_at<=new.classified_at;
 if request.oncology_designation_id is null or milestone.id is null
    or (prior_milestone.id is not null and prior_milestone.case_id<>milestone.case_id) then
  raise exception 'oncology priority milestone does not match the phase, unit or case history' using errcode='23514';
 end if;

 select * into oncology_case from lc_private.municipal_oncology_cases c
 where (c.company_id,c.id,c.branch_id,c.patient_id,c.citizen_id)=
       (new.company_id,milestone.case_id,request.requesting_branch_id,milestone.patient_id,request.citizen_id)
 for share;
 if oncology_case.id is null or not (
  oncology_case.regulation_id is not distinct from request.id or exists (
   select from lc_private.municipal_oncology_case_events e
   where (e.company_id,e.case_id,e.regulation_id)=(new.company_id,oncology_case.id,request.id)
    and e.event_kind='diagnostic_referral' and e.event_at<=new.classified_at
    and e.recorded_at<=new.classified_at
  )
 ) then raise exception 'oncology priority requires a request linked to the case' using errcode='23514'; end if;
 if exists (
  select from lc_private.municipal_oncology_case_events e
  where (e.company_id,e.case_id)=(new.company_id,oncology_case.id)
    and (e.event_kind='closure' or (criterion_phase='suspicion' and e.event_kind='diagnosis_confirmed'))
 ) then raise exception 'oncology priority requires the current phase of an open case' using errcode='23514'; end if;

 perform 1 from lc_private.municipal_oncology_center_designations d
 join lc_private.municipal_regulation_centers c on (c.company_id,c.id,c.branch_id)=(d.company_id,d.center_id,d.branch_id)
 join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(d.company_id,d.branch_id)
 where (d.company_id,d.id,d.center_id,d.branch_id)=
       (new.company_id,request.oncology_designation_id,request.center_id,request.requesting_branch_id)
   and c.active and u.active and d.revoked_at is null
   and d.effective_validity @> new.classified_at and new.classified_at<=clock_timestamp()
   and d.effective_validity @> clock_timestamp()
 for share of d,c,u;
 if not found then raise exception 'oncology priority requires an effective designation' using errcode='23514'; end if;
 select r.staff_id into regulator_staff from lc_private.municipal_regulation_assignments a
 join lc_private.municipal_regulators r on (r.company_id,r.id,r.center_id)=(a.company_id,a.regulator_id,a.center_id)
 where (a.company_id,a.id,a.request_id)=(new.company_id,new.assignment_id,request.id)
  and r.branch_id=request.requesting_branch_id;
 if not lc_private.clinical_documentation_actor_active(new.company_id,request.requesting_branch_id,regulator_staff) then
  raise exception 'oncology priority requires an active regulator in the same unit' using errcode='23514';
 end if;
 return new;
end
$$;
create trigger zz_oncology_priority_classification_guard before insert
 on lc_private.municipal_regulation_classifications for each row
 execute function lc_private.guard_oncology_priority_classification();

create function lc_private.guard_oncology_priority_queue()
returns trigger language plpgsql security invoker set search_path='' as $$
declare classified_milestone uuid;
begin
 select c.oncology_milestone_id into classified_milestone from lc_private.municipal_regulation_classifications c
 where (c.company_id,c.id,c.request_id)=(new.company_id,new.classification_id,new.request_id);
 if classified_milestone is not null and new.oncology_milestone_id is distinct from classified_milestone then
  raise exception 'queue milestone differs from the oncology priority classification' using errcode='23514';
 end if;
 return new;
end
$$;
create trigger zzz_oncology_priority_queue_guard before insert
 on lc_private.municipal_regulation_queue_entries for each row
 execute function lc_private.guard_oncology_priority_queue();

revoke all on function lc_private.guard_oncology_priority_criterion(),lc_private.guard_oncology_priority_classification(),
 lc_private.guard_oncology_priority_queue() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_prioritized_queue with
 (security_invoker=true,security_barrier=true) as
select q.company_id,q.center_id,q.branch_id,q.case_id,q.entry_id,q.request_id,q.enrolled_at,q.current_phase,q.status,
 c.id as latest_classification_id,
 case when q.status<>'waiting' then 'unavailable'
      when validity.eligible then 'classified'
      else 'pending_human_classification' end as priority_status,
 case when validity.eligible then p.priority_rank end as priority_rank,
 case when validity.eligible then p.code end as criterion_code,
 case when validity.eligible then v.id end as priority_protocol_version_id,
 case when validity.eligible then c.classified_at end as priority_classified_at
from lc_private.municipal_oncology_regulation_queue q
left join lc_private.municipal_regulation_classifications c
 on (c.company_id,c.request_id)=(q.company_id,q.request_id)
 and not exists (select from lc_private.municipal_regulation_classifications later
                 where (later.company_id,later.supersedes_id)=(c.company_id,c.id))
left join lc_private.municipal_regulation_priority_criteria p
 on (p.company_id,p.id,p.version_id)=(c.company_id,c.criterion_id,c.version_id)
left join lc_private.municipal_regulation_protocol_versions v on (v.company_id,v.id)=(c.company_id,c.version_id)
left join lc_private.municipal_oncology_case_events m on (m.company_id,m.id)=(c.company_id,c.oncology_milestone_id)
cross join lateral (
 select coalesce(q.status='waiting' and m.case_id=q.case_id and p.oncology_phase=q.current_phase
  and v.validity @> (statement_timestamp() at time zone 'America/Sao_Paulo')::date,false) as eligible
) validity;
revoke all on lc_private.municipal_oncology_prioritized_queue from public,anon,authenticated,service_role;
