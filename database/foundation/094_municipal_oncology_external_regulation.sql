-- 094: document external routing using the existing oncology reference and provider safeguards.
alter table lc_private.municipal_oncology_case_events
 add column external_route_kind text,
 add column external_route_reference text,
 add column external_route_outbound_id uuid,
 add column external_route_inbound_id uuid,
 add constraint oncology_external_route_fields_check check (
  num_nonnulls(external_route_kind,external_route_reference,external_route_outbound_id,external_route_inbound_id)=0
  or (num_nonnulls(external_route_kind,external_route_reference,external_route_outbound_id,external_route_inbound_id)=4
   and regulation_reference_queue_id is not null
   and external_route_kind in ('intermunicipal','state')
   and length(btrim(external_route_reference))>0
   and external_route_outbound_id<>external_route_inbound_id)
 ),
 add constraint oncology_external_route_outbound_fk foreign key(company_id,external_route_outbound_id,branch_id)
  references lc_private.municipal_sharing_authorizations(company_id,id,branch_id),
 add constraint oncology_external_route_inbound_fk foreign key(company_id,external_route_inbound_id,branch_id)
  references lc_private.municipal_sharing_authorizations(company_id,id,branch_id);
create index oncology_external_route_outbound_idx
 on lc_private.municipal_oncology_case_events(company_id,external_route_outbound_id,branch_id)
 where external_route_outbound_id is not null;
create index oncology_external_route_inbound_idx
 on lc_private.municipal_oncology_case_events(company_id,external_route_inbound_id,branch_id)
 where external_route_inbound_id is not null;

create or replace function lc_private.guard_oncology_regulation_reference()
returns trigger language plpgsql security invoker set search_path='' as $$
declare checked_at timestamptz;
begin
 if new.regulation_reference_queue_id is null then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology reference requires read committed' using errcode='25001';
 end if;
 -- The 081 guard already locked the case. Serialize against queue withdrawal.
 perform 1 from lc_private.municipal_regulation_queue_entries q
 where (q.company_id,q.id)=(new.company_id,new.regulation_reference_queue_id)
   and q.oncology_milestone_id is not null
 for update;
 if not found and new.external_route_kind is null then
  raise exception 'oncology reference requires a waiting case, assigned regulator and eligible local offer' using errcode='23514';
 end if;
 if new.external_route_kind is not null then
  -- Revocations and new accreditation decisions reference these rows by foreign key.
  perform 1 from lc_private.municipal_provider_credentials c
  join lc_private.municipal_regulation_offers o on (o.company_id,o.credential_id)=(c.company_id,c.id)
  where (o.company_id,o.id)=(new.company_id,new.regulation_reference_offer_id)
  for update of c;
  perform 1 from lc_private.municipal_sharing_authorizations a
  where (a.company_id,a.branch_id)=(new.company_id,new.branch_id)
   and a.id in (new.external_route_outbound_id,new.external_route_inbound_id)
  order by a.id for update;
 end if;
 checked_at:=clock_timestamp();
 new.recorded_at:=checked_at;
 if new.event_at>checked_at or not exists (
  select from lc_private.municipal_oncology_regulation_queue q
  join lc_private.municipal_regulation_requests r on (r.company_id,r.id)=(q.company_id,q.request_id)
  join lc_private.municipal_oncology_cases c on (c.company_id,c.id,c.patient_id)=(q.company_id,q.case_id,new.patient_id)
  join lc_private.municipal_regulation_offers o on
   (o.company_id,o.id,o.center_id,o.service_id)=
   (q.company_id,new.regulation_reference_offer_id,q.center_id,r.service_id)
  join lc_private.municipal_regulation_demand_items i on (i.company_id,i.id)=(q.company_id,q.demand_id)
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
   and o.recorded_at<=new.event_at
   and o.period @> (new.event_at at time zone 'America/Sao_Paulo')::date
   and o.period @> (clock_timestamp() at time zone 'America/Sao_Paulo')::date
   and service.active
   and (case when new.external_route_kind is null then
    o.own_branch_id=q.branch_id and o.credential_id is null and exists (
     select from lc_private.municipal_health_services s
     join public.branch_services b on (b.company_id,b.branch_id,b.service_id)=(s.company_id,s.branch_id,s.service_id)
     where (s.company_id,s.branch_id,s.service_id)=(o.company_id,o.own_branch_id,o.service_id)
       and s.enabled and b.active
     for share of s,b)
   else
    o.own_branch_id is null and o.credential_id is not null
    and lc_private.portal_referral_valid(q.company_id,q.entry_id,o.credential_id,o.service_id,
     q.branch_id,new.external_route_outbound_id,new.external_route_inbound_id,new.event_at,checked_at+interval '1 microsecond')
    and exists (
     select from lc_private.municipal_sharing_authorizations a
     join lc_private.municipal_sharing_authorizations b on b.company_id=a.company_id
     where (a.company_id,a.id,b.id)=(q.company_id,new.external_route_outbound_id,new.external_route_inbound_id)
       and greatest(a.recorded_at,b.recorded_at)<=new.event_at)
   end)
   and (o.specialty_id is null or (o.specialty_category_id,o.specialty_id)=(i.specialty_category_id,i.specialty_id))
   and exists (
    select from lc_private.municipal_regulation_assignments a
    join lc_private.municipal_regulators actor on (actor.company_id,actor.id,actor.center_id)=
     (a.company_id,a.regulator_id,a.center_id)
    where (a.company_id,a.request_id,a.center_id)=(q.company_id,q.request_id,q.center_id)
     and (actor.branch_id,actor.staff_id,actor.category_id)=(new.branch_id,new.staff_id,new.category_id)
     and a.assignment_window @> new.event_at and a.assignment_window @> clock_timestamp())
  for share of o,service,designation,center,unit
 ) then
  if new.external_route_kind is null then
   raise exception 'oncology reference requires a waiting case, assigned regulator and eligible local offer' using errcode='23514';
  end if;
  raise exception 'external oncology reference requires a waiting case and an authorized provider offer' using errcode='23514';
 end if;
 return new;
end
$$;
create or replace view lc_private.municipal_oncology_regulation_references
with (security_invoker=true,security_barrier=true) as
select q.company_id,q.branch_id,q.case_id,q.request_id,q.entry_id,q.status as queue_status,
 e.id as reference_event_id,e.event_at as referred_at,e.staff_id as regulator_staff_id,
 o.id as offer_id,o.own_branch_id as destination_branch_id,o.service_id
from lc_private.municipal_oncology_case_events e
join lc_private.municipal_oncology_regulation_queue q on (q.company_id,q.entry_id,q.case_id,q.branch_id)=
 (e.company_id,e.regulation_reference_queue_id,e.case_id,e.branch_id)
join lc_private.municipal_regulation_offers o on (o.company_id,o.id)=(e.company_id,e.regulation_reference_offer_id)
where e.external_route_kind is null;
revoke all on lc_private.municipal_oncology_regulation_references from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_external_regulation_references
with (security_invoker=true,security_barrier=true) as
select q.company_id,q.branch_id,q.case_id,q.request_id,q.entry_id,q.status as queue_status,
 e.id as reference_event_id,e.event_at as referred_at,e.external_route_kind,e.external_route_reference,
 o.id as offer_id,provider.partner_company_id,provider.partner_branch_id,o.service_id,
 lc_private.portal_referral_valid(q.company_id,q.entry_id,o.credential_id,o.service_id,q.branch_id,
  e.external_route_outbound_id,e.external_route_inbound_id,statement_timestamp(),
  statement_timestamp()+interval '1 microsecond')
  and q.status='waiting' and o.period @> (statement_timestamp() at time zone 'America/Sao_Paulo')::date
  and service.active as provider_route_currently_eligible
from lc_private.municipal_oncology_case_events e
join lc_private.municipal_oncology_regulation_queue q on (q.company_id,q.entry_id,q.case_id,q.branch_id)=
 (e.company_id,e.regulation_reference_queue_id,e.case_id,e.branch_id)
join lc_private.municipal_regulation_offers o on (o.company_id,o.id)=(e.company_id,e.regulation_reference_offer_id)
join lc_private.municipal_provider_credentials provider on (provider.company_id,provider.id)=(o.company_id,o.credential_id)
join public.services service on (service.company_id,service.id)=(o.company_id,o.service_id)
where e.external_route_kind is not null;
revoke all on lc_private.municipal_oncology_external_regulation_references from public,anon,authenticated,service_role;
