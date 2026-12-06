-- 093: record the selection of an eligible local offer in the existing care coordination history.
alter table lc_private.municipal_oncology_case_events
 add column regulation_reference_queue_id uuid,
 add column regulation_reference_offer_id uuid,
 add constraint oncology_reference_queue_fk foreign key(company_id,regulation_reference_queue_id)
 references lc_private.municipal_regulation_queue_entries(company_id,id),
 add constraint oncology_reference_offer_fk foreign key(company_id,regulation_reference_offer_id)
 references lc_private.municipal_regulation_offers(company_id,id),
 add constraint oncology_reference_fields_check check (
  (regulation_reference_queue_id is null)=(regulation_reference_offer_id is null)
  and (regulation_reference_queue_id is null or event_kind='care_coordination')
 );
create unique index oncology_reference_queue_idx
 on lc_private.municipal_oncology_case_events(company_id,regulation_reference_queue_id)
 where regulation_reference_queue_id is not null;
create index oncology_reference_offer_idx
 on lc_private.municipal_oncology_case_events(company_id,regulation_reference_offer_id)
 where regulation_reference_offer_id is not null;

create function lc_private.lock_oncology_reference_withdrawal()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 perform 1 from lc_private.municipal_regulation_queue_entries q
 where (q.company_id,q.id)=(new.company_id,new.entry_id) and q.oncology_milestone_id is not null
 for update;
 return new;
end
$$;
create trigger zzz_oncology_reference_withdrawal_lock before insert on lc_private.municipal_regulation_queue_withdrawals
 for each row execute function lc_private.lock_oncology_reference_withdrawal();

create function lc_private.guard_oncology_regulation_reference()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.regulation_reference_queue_id is null then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology reference requires read committed' using errcode='25001';
 end if;
 new.recorded_at:=clock_timestamp();
 -- The 081 guard already locked the case. Serialize against queue withdrawal.
 perform 1 from lc_private.municipal_regulation_queue_entries q
 where (q.company_id,q.id)=(new.company_id,new.regulation_reference_queue_id)
   and q.oncology_milestone_id is not null
 for update;
 if not found or new.event_at>new.recorded_at or not exists (
  select from lc_private.municipal_oncology_regulation_queue q
  join lc_private.municipal_regulation_requests r on (r.company_id,r.id)=(q.company_id,q.request_id)
  join lc_private.municipal_oncology_cases c on (c.company_id,c.id,c.patient_id)=(q.company_id,q.case_id,new.patient_id)
  join lc_private.municipal_regulation_offers o on
   (o.company_id,o.id,o.center_id,o.service_id,o.own_branch_id)=
   (q.company_id,new.regulation_reference_offer_id,q.center_id,r.service_id,q.branch_id)
  join lc_private.municipal_regulation_demand_items i on (i.company_id,i.id)=(q.company_id,q.demand_id)
  join lc_private.municipal_health_services s on (s.company_id,s.branch_id,s.service_id)=(o.company_id,o.own_branch_id,o.service_id)
  join public.branch_services b on (b.company_id,b.branch_id,b.service_id)=(s.company_id,s.branch_id,s.service_id)
  join public.services service on (service.company_id,service.id)=(o.company_id,o.service_id)
  join lc_private.municipal_oncology_center_designations designation
   on (designation.company_id,designation.id)=(r.company_id,r.oncology_designation_id)
  join lc_private.municipal_regulation_centers center on (center.company_id,center.id)=(q.company_id,q.center_id)
  join lc_private.municipal_health_units unit on (unit.company_id,unit.branch_id)=(q.company_id,q.branch_id)
  where (q.company_id,q.entry_id,q.branch_id,q.case_id)=
   (new.company_id,new.regulation_reference_queue_id,new.branch_id,new.case_id)
   and q.status='waiting' and q.enrolled_at<=new.event_at
   and designation.revoked_at is null and designation.effective_validity @> new.event_at
   and designation.effective_validity @> clock_timestamp() and center.active and unit.active
   and o.recorded_at<=new.event_at and o.credential_id is null
   and o.period @> (new.event_at at time zone 'America/Sao_Paulo')::date
   and o.period @> (clock_timestamp() at time zone 'America/Sao_Paulo')::date
   and s.enabled and b.active and service.active
   and (o.specialty_id is null or (o.specialty_category_id,o.specialty_id)=(i.specialty_category_id,i.specialty_id))
   and exists (
    select from lc_private.municipal_regulation_assignments a
    join lc_private.municipal_regulators actor on (actor.company_id,actor.id,actor.center_id)=
     (a.company_id,a.regulator_id,a.center_id)
    where (a.company_id,a.request_id,a.center_id)=(q.company_id,q.request_id,q.center_id)
     and (actor.branch_id,actor.staff_id,actor.category_id)=(new.branch_id,new.staff_id,new.category_id)
     and a.assignment_window @> new.event_at and a.assignment_window @> clock_timestamp())
  for share of o,s,b,service,designation,center,unit
 ) then raise exception 'oncology reference requires a waiting case, assigned regulator and eligible local offer' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zzzzz_oncology_regulation_reference_guard before insert on lc_private.municipal_oncology_case_events
 for each row execute function lc_private.guard_oncology_regulation_reference();
revoke all on function lc_private.guard_oncology_regulation_reference(),lc_private.lock_oncology_reference_withdrawal()
 from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_regulation_references
with (security_invoker=true,security_barrier=true) as
select q.company_id,q.branch_id,q.case_id,q.request_id,q.entry_id,q.status as queue_status,
 e.id as reference_event_id,e.event_at as referred_at,e.staff_id as regulator_staff_id,
 o.id as offer_id,o.own_branch_id as destination_branch_id,o.service_id
from lc_private.municipal_oncology_case_events e
join lc_private.municipal_oncology_regulation_queue q on (q.company_id,q.entry_id,q.case_id,q.branch_id)=
 (e.company_id,e.regulation_reference_queue_id,e.case_id,e.branch_id)
join lc_private.municipal_regulation_offers o on (o.company_id,o.id)=(e.company_id,e.regulation_reference_offer_id);
revoke all on lc_private.municipal_oncology_regulation_references from public,anon,authenticated,service_role;
