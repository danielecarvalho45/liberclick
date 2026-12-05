-- 082b: non-destructive structural corrections. Investigation 083 remains separate.

-- A04: require the central branch service to be active for new offers and openings.
-- Historical events on existing cases retain the previous access and validity rules.
create function lc_private.specialty_branch_service_active(p_company uuid,p_branch uuid,p_service uuid)
returns boolean language plpgsql security invoker set search_path='' as $$
begin
  perform 1 from public.branch_services b
  where (b.company_id,b.branch_id,b.service_id)=(p_company,p_branch,p_service)
    and b.active
  for share;
  return found;
end
$$;
revoke all on function lc_private.specialty_branch_service_active(uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function lc_private.guard_municipal_specialty() returns trigger language plpgsql security invoker set search_path='' as $$
declare o lc_private.municipal_specialty_offerings%rowtype; c lc_private.municipal_specialty_cases%rowtype; day date;
begin
if TG_OP<>'INSERT' then raise exception 'immutable specialty history' using errcode='23514';end if;
if TG_TABLE_NAME='municipal_specialty_offerings' then
if not lc_private.specialty_branch_service_active(new.company_id,new.branch_id,new.service_id) then
  raise exception 'inactive specialty offering service' using errcode='23514';
end if;
if not exists(select 1 from lc_private.municipal_health_units u join public.branch_services b on (b.company_id,b.branch_id)=(u.company_id,u.branch_id) join public.services s on (s.company_id,s.id)=(b.company_id,b.service_id) join lc_private.health_specialties k on k.company_id=u.company_id join lc_private.health_professional_categories h on (h.company_id,h.id)=(k.company_id,k.category_id) where (u.company_id,u.branch_id,b.service_id,k.category_id,k.id)=(new.company_id,new.branch_id,new.service_id,new.category_id,new.specialty_id) and u.active and s.active and k.active and h.active) then raise exception 'inactive specialty offering' using errcode='23514';end if;
return new;
end if;
if TG_TABLE_NAME='municipal_specialty_cases' then
day:=new.opened_on;
select * into o from lc_private.municipal_specialty_offerings where (company_id,id,branch_id,category_id,specialty_id)=(new.company_id,new.offering_id,new.branch_id,new.category_id,new.specialty_id);
if o.id is not null and not lc_private.specialty_branch_service_active(new.company_id,new.branch_id,o.service_id) then
  raise exception 'inactive specialty opening service' using errcode='23514';
end if;
if day>(new.recorded_at at time zone 'America/Sao_Paulo')::date then raise exception 'future specialty case' using errcode='23514';end if;
if not exists(select 1 from lc_private.municipal_citizens x where (x.company_id,x.id,x.patient_id)=(new.company_id,new.citizen_id,new.patient_id)) then raise exception 'invalid specialty citizen' using errcode='23514';end if;
if new.regulation_id is not null and not exists(select 1 from lc_private.municipal_regulation_requests x where (x.company_id,x.id,x.citizen_id,x.service_id)=(new.company_id,new.regulation_id,new.citizen_id,o.service_id)) then raise exception 'invalid specialty regulation' using errcode='23514';end if;
if new.origin_enrollment_id is not null and not exists(select 1 from lc_private.municipal_care_pathway_enrollments x where (x.company_id,x.id,x.citizen_id,x.patient_id)=(new.company_id,new.origin_enrollment_id,new.citizen_id,new.patient_id) and x.validity @> day and not exists(select 1 from lc_private.municipal_care_pathway_events e where (e.company_id,e.enrollment_id)=(x.company_id,x.id) and e.event_kind='closure')) then raise exception 'invalid specialty origin' using errcode='23514';end if;
else
day:=(new.event_at at time zone 'America/Sao_Paulo')::date;
select * into c from lc_private.municipal_specialty_cases where (company_id,id,branch_id,patient_id,category_id,specialty_id)=(new.company_id,new.case_id,new.branch_id,new.patient_id,new.category_id,new.specialty_id) for update;
select * into o from lc_private.municipal_specialty_offerings where (company_id,id)=(c.company_id,c.offering_id);
if c.id is null or day<c.opened_on or new.recorded_at<c.recorded_at or exists(select 1 from lc_private.municipal_specialty_events e where (e.company_id,e.case_id)=(c.company_id,c.id) and (e.event_kind='closure' or e.event_at>new.event_at)) then raise exception 'invalid specialty chronology' using errcode='23514';end if;
if new.due_on is not null and new.due_on<day then raise exception 'invalid specialty due date' using errcode='23514';end if;
if new.encounter_id is not null and not exists(select 1 from lc_private.clinical_encounters x where (x.company_id,x.branch_id,x.patient_id,x.id)=(new.company_id,new.branch_id,new.patient_id,new.encounter_id) and x.status='completed' and x.ended_at<=new.event_at) then raise exception 'invalid specialty encounter' using errcode='23514';end if;
if new.clinical_followup_id is not null and not exists(select 1 from lc_private.clinical_followups x where (x.company_id,x.branch_id,x.patient_id,x.id)=(new.company_id,new.branch_id,new.patient_id,new.clinical_followup_id)) then raise exception 'invalid specialty followup' using errcode='23514';end if;
if new.therapy_plan_id is not null and not exists(select 1 from lc_private.clinical_therapy_plans x where (x.company_id,x.branch_id,x.patient_id,x.id)=(new.company_id,new.branch_id,new.patient_id,new.therapy_plan_id)) then raise exception 'invalid specialty plan' using errcode='23514';end if;
if new.counterreference_id is not null then raise exception 'counterreference linkage requires validated authorization mapping' using errcode='23514';end if;
end if;
if o.id is null or not(o.validity @> day) or not exists(select 1 from lc_private.municipal_health_units u join public.staff_services b on (b.company_id,b.branch_id)=(u.company_id,u.branch_id) join public.services sv on (sv.company_id,sv.id)=(b.company_id,b.service_id) join public.staff st on (st.company_id,st.id)=(b.company_id,b.staff_id) join public.staff_branches sb on (sb.company_id,sb.branch_id,sb.staff_id)=(b.company_id,b.branch_id,b.staff_id) join lc_private.health_staff_categories k on (k.company_id,k.staff_id)=(b.company_id,b.staff_id) join lc_private.health_staff_specialties h on (h.company_id,h.staff_id,h.category_id)=(k.company_id,k.staff_id,k.category_id) join lc_private.health_specialties sp on (sp.company_id,sp.category_id,sp.id)=(h.company_id,h.category_id,h.specialty_id) join lc_private.health_professional_categories pc on (pc.company_id,pc.id)=(sp.company_id,sp.category_id) where (b.company_id,b.branch_id,b.staff_id,b.service_id,k.category_id,h.specialty_id)=(new.company_id,new.branch_id,new.staff_id,o.service_id,new.category_id,new.specialty_id) and u.active and b.active and sv.active and st.active and sb.active and k.active and sp.active and pc.active and h.verification_status='verified' and h.verified_at<=new.recorded_at and (h.verified_at at time zone 'America/Sao_Paulo')::date<=day) then raise exception 'invalid specialty professional scope' using errcode='23514';end if;
return new;
end $$;

-- A06: reference the canonical observation; retain existing historical snapshots.

alter table lc_private.care_vital_observations
  add constraint care_vital_observation_scope_key unique(company_id,branch_id,patient_id,id);
alter table lc_private.municipal_child_assessments
  add column weight_observation_id uuid,
  add column height_observation_id uuid,
  add constraint municipal_child_weight_observation_fk
    foreign key (company_id,branch_id,patient_id,weight_observation_id)
    references lc_private.care_vital_observations(company_id,branch_id,patient_id,id),
  add constraint municipal_child_height_observation_fk
    foreign key (company_id,branch_id,patient_id,height_observation_id)
    references lc_private.care_vital_observations(company_id,branch_id,patient_id,id);
create index municipal_child_weight_observation_idx
  on lc_private.municipal_child_assessments(company_id,branch_id,patient_id,weight_observation_id)
  where weight_observation_id is not null;
create index municipal_child_height_observation_idx
  on lc_private.municipal_child_assessments(company_id,branch_id,patient_id,height_observation_id)
  where height_observation_id is not null;

create function lc_private.child_canonical_measurement(
  p_company uuid,p_branch uuid,p_patient uuid,p_observation uuid,p_at timestamptz,p_metric text
) returns numeric language sql stable security invoker set search_path='' as $$
  select case
    when p_metric='weight' and v.unit_code='kg' then v.measured_value
    when p_metric='height' and v.unit_code='cm' then v.measured_value
    when p_metric='height' and v.unit_code='m' then v.measured_value*100
  end
  from lc_private.care_vital_observations v
  where (v.company_id,v.branch_id,v.patient_id,v.id)=(p_company,p_branch,p_patient,p_observation)
    and v.metric_code=p_metric and v.measured_value>0 and v.observed_at<=p_at
$$;
revoke all on function lc_private.child_canonical_measurement(uuid,uuid,uuid,uuid,timestamptz,text)
  from public,anon,authenticated,service_role;

create or replace function lc_private.guard_municipal_child() returns trigger language plpgsql security invoker set search_path='' as $$
declare e lc_private.municipal_child_enrollments%rowtype; day date; dob date; tm timestamptz; canonical numeric;
begin
 if TG_OP<>'INSERT' then raise exception 'immutable child care history' using errcode='23514';end if;
 if TG_TABLE_NAME='municipal_child_enrollments' then
  day:=new.opened_on;
  if not exists(select 1 from lc_private.municipal_care_pathway_enrollments x where (x.company_id,x.id,x.citizen_id,x.patient_id,x.branch_id)=(new.company_id,new.enrollment_id,new.citizen_id,new.patient_id,new.branch_id) and x.validity @> day and not exists(select 1 from lc_private.municipal_care_pathway_events y where (y.company_id,y.enrollment_id)=(x.company_id,x.id) and y.event_kind='closure')) then raise exception 'invalid child pathway scope' using errcode='23514';end if;
  select birth_date into dob from lc_private.municipal_citizens where (company_id,id,patient_id)=(new.company_id,new.citizen_id,new.patient_id);
 else
  select * into e from lc_private.municipal_child_enrollments where (company_id,id,branch_id,patient_id)=(new.company_id,new.child_id,new.branch_id,new.patient_id) for update;
  if TG_TABLE_NAME='municipal_child_assessments' then tm:=new.assessed_at;else tm:=new.event_at;end if;
  day:=(tm at time zone 'America/Sao_Paulo')::date;
  if e.id is null or day<e.opened_on or new.recorded_at<e.recorded_at or exists(select 1 from lc_private.municipal_child_followup_events x where (x.company_id,x.child_id)=(e.company_id,e.id) and x.event_kind='closure') then raise exception 'invalid child care chronology' using errcode='23514';end if;
  select birth_date into dob from lc_private.municipal_citizens where (company_id,id)=(e.company_id,e.citizen_id);
  if TG_TABLE_NAME='municipal_child_assessments' then

   if new.weight_observation_id is not null then
    canonical:=lc_private.child_canonical_measurement(new.company_id,new.branch_id,new.patient_id,
      new.weight_observation_id,new.assessed_at,'weight');
    if canonical is null or (new.weight_kg is not null and new.weight_kg<>round(canonical,3)) then
     raise exception 'invalid canonical child weight' using errcode='23514';
    end if;
   end if;
   if new.height_observation_id is not null then
    canonical:=lc_private.child_canonical_measurement(new.company_id,new.branch_id,new.patient_id,
      new.height_observation_id,new.assessed_at,'height');
    if canonical is null or (new.height_cm is not null and new.height_cm<>round(canonical,2)) then
     raise exception 'invalid canonical child height' using errcode='23514';
    end if;
   end if;
   if new.encounter_id is not null and not exists(select 1 from lc_private.clinical_encounters x where (x.company_id,x.id,x.branch_id,x.patient_id)=(new.company_id,new.encounter_id,new.branch_id,new.patient_id)) then raise exception 'encounter outside child scope' using errcode='23514';end if;
  else
   if new.vaccine_followup_id is not null and not exists(select 1 from lc_private.vaccine_followups x where (x.company_id,x.id,x.patient_id)=(new.company_id,new.vaccine_followup_id,new.patient_id)) then raise exception 'vaccination outside child scope' using errcode='23514';end if;
   if new.clinical_followup_id is not null and not exists(select 1 from lc_private.clinical_followups x where (x.company_id,x.id,x.patient_id)=(new.company_id,new.clinical_followup_id,new.patient_id)) then raise exception 'followup outside child scope' using errcode='23514';end if;
   if new.regulation_id is not null and not exists(select 1 from lc_private.municipal_regulation_requests x where (x.company_id,x.id,x.citizen_id)=(new.company_id,new.regulation_id,e.citizen_id)) then raise exception 'referral outside child scope' using errcode='23514';end if;
   if new.event_kind='closure' and (exists(select 1 from lc_private.municipal_child_assessments x where (x.company_id,x.child_id)=(e.company_id,e.id) and x.assessed_at>tm) or exists(select 1 from lc_private.municipal_child_followup_events x where (x.company_id,x.child_id)=(e.company_id,e.id) and x.event_at>tm)) then raise exception 'closure precedes child records' using errcode='23514';end if;
  end if;
 end if;
 if dob is null or day<dob or day>=(dob+interval '20 years')::date then raise exception 'child care age outside program scope' using errcode='23514';end if;
 if not exists(select 1 from public.staff s join public.staff_branches b on (b.company_id,b.staff_id)=(s.company_id,s.id) join lc_private.health_staff_categories c on (c.company_id,c.staff_id)=(s.company_id,s.id) where (s.company_id,s.id,b.branch_id,c.category_id)=(new.company_id,new.staff_id,new.branch_id,new.category_id) and s.active and b.active and c.active) then raise exception 'inactive child care professional' using errcode='23514';end if;
 return new;
end $$;

-- A07: share territorial validation and retain each role's allowed domain.

create function lc_private.municipal_assignment_territory_valid(
  p_company uuid,p_branch uuid,p_team uuid,p_boundary uuid,p_microarea uuid,p_area uuid,
  p_validity daterange,p_purpose text,p_team_kind text
) returns boolean language sql stable security invoker set search_path='' as $$
  select exists (
    select 1 from lc_private.municipal_microarea_boundaries b
    join lc_private.municipal_microareas m on (m.company_id,m.id)=(b.company_id,b.microarea_id)
    join lc_private.municipal_territorial_teams t on t.company_id=b.company_id
    where (b.company_id,b.id,b.microarea_id,b.area_id)=(p_company,p_boundary,p_microarea,p_area)
      and (t.id,t.branch_id)=(p_team,p_branch) and t.active
      and b.validity @> p_validity and m.purpose in (p_purpose,'shared')
      and t.team_kind in (p_team_kind,'integrated')
  )
$$;
revoke all on function lc_private.municipal_assignment_territory_valid(
  uuid,uuid,uuid,uuid,uuid,uuid,daterange,text,text
) from public,anon,authenticated,service_role;

create or replace function lc_private.guard_municipal_acs_assignment()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if not lc_private.municipal_assignment_territory_valid(
    new.company_id,new.branch_id,new.team_id,new.microarea_boundary_id,
    new.microarea_id,new.area_id,new.validity,'acs','primary_care'
  ) then
    raise exception 'incompatible ACS territory, team or period' using errcode='23514';
  end if;
  return new;
end
$$;

create or replace function lc_private.guard_municipal_ace_assignment()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if not lc_private.municipal_assignment_territory_valid(
    new.company_id,new.branch_id,new.team_id,new.microarea_boundary_id,
    new.microarea_id,new.area_id,new.validity,'ace','surveillance'
  ) then
    raise exception 'incompatible ACE territory, team or period' using errcode='23514';
  end if;
  return new;
end
$$;

-- A18: associate a school execution with its immutable plan when supplied.

alter table lc_private.municipal_school_actions
  add column planned_action_id uuid,
  add constraint municipal_school_action_plan_fk
    foreign key (company_id,planned_action_id,school_link_id,branch_id)
    references lc_private.municipal_school_actions(company_id,id,school_link_id,branch_id),
  add constraint municipal_school_action_plan_execution_check check (
    planned_action_id is null or
      (planned_action_id<>id and performed_on is not null and performed_on>=planned_on)
  );
create unique index municipal_school_action_execution_idx
  on lc_private.municipal_school_actions(company_id,planned_action_id) where planned_action_id is not null;

create or replace function lc_private.guard_municipal_school_health() returns trigger language plpgsql security invoker set search_path='' as $$
declare l lc_private.municipal_school_aps_links%rowtype; root lc_private.municipal_school_health_followups%rowtype; child lc_private.municipal_child_enrollments%rowtype; day date;
begin
 if TG_OP<>'INSERT' then raise exception 'immutable school health history' using errcode='23514';end if;
 if TG_TABLE_NAME='municipal_school_sites' then return new;end if;
 if TG_TABLE_NAME='municipal_school_aps_links' then
  if not exists(select 1 from lc_private.municipal_aps_teams t join lc_private.municipal_territorial_teams tt on (tt.company_id,tt.id)=(t.company_id,t.id) where (t.company_id,t.id,t.branch_id)=(new.company_id,new.team_id,new.branch_id) and t.aps_kind in ('esf','eap') and tt.active) then raise exception 'invalid school APS team' using errcode='23514';end if;
  return new;
 end if;
 select * into l from lc_private.municipal_school_aps_links where (company_id,id,school_id,branch_id)=(new.company_id,new.school_link_id,new.school_id,new.branch_id);
 if TG_TABLE_NAME='municipal_school_actions' then
  day:=coalesce(new.performed_on,new.planned_on);
  if new.planned_action_id is not null and not exists (
   select 1 from lc_private.municipal_school_actions p
   where (p.company_id,p.id,p.school_link_id,p.school_id,p.branch_id,p.action_kind,p.planned_on)=
         (new.company_id,new.planned_action_id,new.school_link_id,new.school_id,new.branch_id,new.action_kind,new.planned_on)
     and p.performed_on is null
  ) then raise exception 'invalid school action plan' using errcode='23514';end if;
  if not (l.validity @> new.planned_on) or (new.performed_on is not null and (new.performed_on>(new.recorded_at at time zone 'America/Sao_Paulo')::date or not (l.validity @> new.performed_on))) then raise exception 'invalid school action dates' using errcode='23514';end if;
 else
  day:=(new.event_at at time zone 'America/Sao_Paulo')::date;
  select * into child from lc_private.municipal_child_enrollments where (company_id,id,branch_id,patient_id)=(new.company_id,new.child_id,new.branch_id,new.patient_id) for update;
  if child.id is null or day<child.opened_on or exists(select 1 from lc_private.municipal_child_followup_events x where (x.company_id,x.child_id)=(child.company_id,child.id) and x.event_kind='closure') then raise exception 'invalid school child scope' using errcode='23514';end if;
  if not exists(select 1 from lc_private.municipal_care_pathway_enrollments e join lc_private.municipal_aps_citizen_links a on (a.company_id,a.id)=(e.company_id,e.aps_link_id) where (e.company_id,e.id)=(child.company_id,child.enrollment_id) and a.team_id=l.team_id and e.validity @> day and a.validity @> day) then raise exception 'child outside school team scope' using errcode='23514';end if;
  if new.event_kind<>'identified' then
   select * into root from lc_private.municipal_school_health_followups where (company_id,case_key)=(new.company_id,new.case_key) and event_kind='identified' for update;
   if root.id is null or (root.child_id,root.school_link_id,root.concern_kind) is distinct from (new.child_id,new.school_link_id,new.concern_kind) or exists(select 1 from lc_private.municipal_school_health_followups x where (x.company_id,x.case_key)=(new.company_id,new.case_key) and (x.event_kind='closed' or x.event_at>new.event_at)) then raise exception 'invalid school case chronology' using errcode='23514';end if;
  end if;
  if new.action_id is not null and not exists(select 1 from lc_private.municipal_school_actions x where (x.company_id,x.id,x.school_link_id)=(new.company_id,new.action_id,new.school_link_id) and x.performed_on<=day) then raise exception 'school action not performed' using errcode='23514';end if;
  if new.regulation_id is not null and not exists(select 1 from lc_private.municipal_regulation_requests x where (x.company_id,x.id,x.citizen_id)=(new.company_id,new.regulation_id,child.citizen_id)) then raise exception 'referral outside school child scope' using errcode='23514';end if;
  if new.child_event_id is not null and not exists(select 1 from lc_private.municipal_child_followup_events x where (x.company_id,x.id,x.child_id)=(new.company_id,new.child_event_id,new.child_id) and x.event_at<=new.event_at) then raise exception 'child event outside school scope' using errcode='23514';end if;
 end if;
 if l.id is null or not(l.validity @> day) or not exists(select 1 from lc_private.municipal_aps_team_members m join public.staff s on (s.company_id,s.id)=(m.company_id,m.staff_id) join public.staff_branches b on (b.company_id,b.staff_id,b.branch_id)=(m.company_id,m.staff_id,m.branch_id) join lc_private.health_staff_categories c on (c.company_id,c.staff_id,c.category_id)=(m.company_id,m.staff_id,m.category_id) where (m.company_id,m.team_id,m.branch_id,m.staff_id,m.category_id)=(new.company_id,l.team_id,new.branch_id,new.staff_id,new.category_id) and m.validity @> day and s.active and b.active and c.active) then raise exception 'invalid school health professional scope' using errcode='23514';end if;
 return new;
end $$;
