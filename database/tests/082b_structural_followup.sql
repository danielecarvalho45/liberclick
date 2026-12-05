\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.expect_rejection(statement text, expected text) returns void
language plpgsql as $$
begin
  execute statement;
  raise exception 'unexpected acceptance: %', expected;
exception when check_violation or unique_violation or foreign_key_violation then
  if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

create function pg_temp.structural_setup(f jsonb) returns jsonb language plpgsql as $$
declare
  co uuid := (f->>'company_id')::uuid; br uuid := (f->>'branch_id')::uuid;
  st uuid := (f->>'staff_id')::uuid; cat uuid := (f->>'category_id')::uuid;
  pt uuid := (f->>'patient_id')::uuid; cz uuid := (f->>'citizen_id')::uuid;
  d date := (now() at time zone 'America/Sao_Paulo')::date-1;
  v daterange := daterange(d-10,d+10);
  shape lc_geo.geometry := lc_geo.st_geomfromtext('MULTIPOLYGON(((0 0,1 0,1 1,0 1,0 0)))',4326);
  district uuid; district_boundary uuid; area uuid; area_boundary uuid; micro uuid; micro_boundary uuid;
  team uuid; team_area uuid; citizen_link uuid; pathway uuid; version_id uuid; enrollment uuid; child uuid;
  school uuid; school_link uuid; plan uuid; specialty uuid; service uuid;
  encounter uuid; context_id uuid; weight uuid; height uuid; wrong_unit uuid; other_branch_weight uuid;
begin
  update lc_private.municipal_citizens set birth_date=d-3650 where (company_id,id)=(co,cz);
  insert into lc_private.municipal_health_districts(company_id,code,name,territory_kind)
    values(co,'district','Ficticio','urban') returning id into district;
  insert into lc_private.municipal_district_boundaries(company_id,district_id,boundary,validity,source_ref)
    values(co,district,shape,v,'ficticia') returning id into district_boundary;
  insert into lc_private.municipal_coverage_areas(company_id,district_id,branch_id,code,name,territory_kind)
    values(co,district,br,'area','Ficticia','urban') returning id into area;
  insert into lc_private.municipal_coverage_boundaries(company_id,area_id,district_id,district_boundary_id,boundary,validity,source_ref)
    values(co,area,district,district_boundary,shape,v,'ficticia') returning id into area_boundary;
  insert into lc_private.municipal_microareas(company_id,area_id,code,name,territory_kind,purpose)
    values(co,area,'micro','Ficticia','urban','shared') returning id into micro;
  insert into lc_private.municipal_microarea_boundaries(company_id,microarea_id,area_id,coverage_boundary_id,boundary,validity,source_ref)
    values(co,micro,area,area_boundary,shape,v,'ficticia') returning id into micro_boundary;

  insert into lc_private.municipal_territorial_teams(company_id,branch_id,code,name,team_kind)
    values(co,br,'team','Ficticia','integrated') returning id into team;
  insert into lc_private.municipal_acs_agents(company_id,staff_id,category_id,qualification_ref)
    values(co,st,cat,'ficticia');
  insert into lc_private.municipal_ace_agents(company_id,staff_id,category_id,qualification_ref)
    values(co,st,cat,'ficticia');
  insert into lc_private.municipal_acs_assignments(company_id,staff_id,team_id,branch_id,area_id,microarea_id,microarea_boundary_id,assignment_kind,validity,act_ref)
    values(co,st,team,br,area,micro,micro_boundary,'primary',v,'ficticia');
  insert into lc_private.municipal_ace_assignments(company_id,staff_id,team_id,branch_id,area_id,microarea_id,microarea_boundary_id,assignment_kind,validity,act_ref)
    values(co,st,team,br,area,micro,micro_boundary,'primary',v,'ficticia');

  insert into lc_private.municipal_aps_units(company_id,branch_id,unit_type,designation_ref)
    values(co,br,'ubs','ficticia');
  insert into lc_private.municipal_aps_teams(company_id,id,branch_id,aps_kind,designation_ref)
    values(co,team,br,'esf','ficticia');
  insert into lc_private.municipal_aps_team_members(company_id,team_id,branch_id,staff_id,category_id,weekly_hours,validity,act_ref)
    values(co,team,br,st,cat,40,v,'ficticia');
  insert into lc_private.municipal_aps_team_areas(company_id,team_id,branch_id,area_id,validity,act_ref)
    values(co,team,br,area,v,'ficticia') returning id into team_area;
  insert into lc_private.municipal_aps_citizen_links(company_id,citizen_id,team_id,team_area_id,validity,link_ref)
    values(co,cz,team,team_area,v,'ficticia') returning id into citizen_link;
  insert into lc_private.municipal_care_pathways(company_id,code,name)
    values(co,'children','Ficticia') returning id into pathway;
  insert into lc_private.municipal_care_pathway_versions(company_id,pathway_id,version_no,validity,protocol_ref,approval_ref)
    values(co,pathway,1,v,'ficticia','ficticia') returning id into version_id;
  insert into lc_private.municipal_care_pathway_enrollments(company_id,pathway_id,version_id,citizen_id,aps_link_id,branch_id,patient_id,staff_id,category_id,validity,reason)
    values(co,pathway,version_id,cz,citizen_link,br,pt,st,cat,v,'ficticia') returning id into enrollment;
  insert into lc_private.municipal_child_enrollments(company_id,enrollment_id,citizen_id,patient_id,branch_id,opened_on,staff_id,category_id)
    values(co,enrollment,cz,pt,br,d,st,cat) returning id into child;

  insert into lc_private.clinical_encounters(company_id,branch_id,patient_id,customer_id,kind,status,started_at,ended_at)
    select co,br,pt,customer_id,'individual','completed',now()-interval '2h',now()-interval '1h'
    from lc_private.clinical_patients where id=pt returning id into encounter;
  insert into lc_private.care_contexts(company_id,branch_id,patient_id,encounter_id)
    values(co,br,pt,encounter) returning id into context_id;
  insert into lc_private.care_vital_observations(company_id,branch_id,patient_id,context_id,staff_id,category_id,metric_code,measured_value,unit_code,observed_at)
    values(co,br,pt,context_id,st,cat,'weight',35,'kg',now()-interval '1h') returning id into weight;
  insert into lc_private.care_vital_observations(company_id,branch_id,patient_id,context_id,staff_id,category_id,metric_code,measured_value,unit_code,observed_at)
    values(co,br,pt,context_id,st,cat,'height',1.45,'m',now()-interval '1h') returning id into height;
  insert into lc_private.care_vital_observations(company_id,branch_id,patient_id,context_id,staff_id,category_id,metric_code,measured_value,unit_code,observed_at)
    values(co,br,pt,context_id,st,cat,'weight',80,'lb',now()-interval '1h') returning id into wrong_unit;
  insert into lc_private.care_contexts(company_id,branch_id,patient_id,encounter_id)
    values(co,(f->>'sister')::uuid,pt,(f->>'encounter_id')::uuid) returning id into context_id;
  insert into lc_private.care_vital_observations(company_id,branch_id,patient_id,context_id,staff_id,category_id,metric_code,measured_value,unit_code,observed_at)
    values(co,(f->>'sister')::uuid,pt,context_id,st,cat,'weight',35,'kg',now()-interval '1h') returning id into other_branch_weight;

  insert into lc_private.municipal_school_sites(company_id,school_code,name,network_kind)
    values(co,'school','Ficticia','municipal') returning id into school;
  insert into lc_private.municipal_school_aps_links(company_id,school_id,team_id,branch_id,validity,act_ref)
    values(co,school,team,br,v,'ficticia') returning id into school_link;
  insert into lc_private.municipal_school_actions(company_id,school_id,school_link_id,branch_id,staff_id,category_id,event_key,action_kind,planned_on)
    values(co,school,school_link,br,st,cat,gen_random_uuid(),'nutrition',d) returning id into plan;

  insert into lc_private.health_specialties(company_id,category_id,name)
    values(co,cat,'Ficticia') returning id into specialty;
  insert into public.services(company_id,name) values(co,'Especialidade ficticia') returning id into service;
  insert into public.branch_services(company_id,branch_id,service_id,active)
    values(co,br,service,true),(co,(f->>'sister')::uuid,service,false);

  insert into public.staff_services(company_id,branch_id,staff_id,service_id)
    values(co,br,st,service);
  insert into lc_private.health_staff_specialties(company_id,staff_id,category_id,specialty_id,verification_status,verified_at)
    values(co,st,cat,specialty,'verified',now()-interval '5 days');

  return f||jsonb_build_object('enrollment',enrollment,'area',area,'micro',micro,'boundary',micro_boundary,'team',team,'child',child,
    'plan',plan,'weight',weight,'height',height,'wrong_unit',wrong_unit,'other_branch_weight',other_branch_weight,
    'specialty',specialty,'service',service,'d',d);
end
$$;

update screening_fixtures set fixture=pg_temp.structural_setup(fixture);

do $$
declare
  a jsonb := (select fixture from screening_fixtures where label='A');
  b jsonb := (select fixture from screening_fixtures where label='B');
  plan uuid := (a->>'plan')::uuid;
  specialty_case uuid;
  opening text;
  assessment_format text := 'insert into lc_private.municipal_child_assessments
    (company_id,child_id,branch_id,patient_id,staff_id,category_id,event_key,assessed_at,
     development_status,nutrition_status,notes,weight_observation_id,height_observation_id,weight_kg,height_cm)
    values (%L,%L,%L,%L,%L,%L,gen_random_uuid(),now(),''not_assessed'',''not_assessed'',''ficticia'',%L,%L,%L,%L)';
  assessment text;
  execution_format text := 'insert into lc_private.municipal_school_actions
    (company_id,school_id,school_link_id,branch_id,staff_id,category_id,event_key,action_kind,planned_on,
     performed_on,participants_count,planned_action_id)
    select company_id,school_id,school_link_id,branch_id,staff_id,category_id,gen_random_uuid(),
      %L,planned_on,planned_on,1,%L
    from lc_private.municipal_school_actions where id=%L';
  offer_format text := 'insert into lc_private.municipal_specialty_offerings
    (company_id,branch_id,service_id,category_id,specialty_id,validity,act_ref)
    values (%L,%L,%L,%L,%L,daterange(current_date-2,current_date+2),''ficticia'')';
begin
  assessment:=format(assessment_format,a->>'company_id',a->>'child',a->>'branch_id',a->>'patient_id',
    a->>'staff_id',a->>'category_id',a->>'weight',a->>'height',null,145);
  execute assessment;
  execute format(assessment_format,a->>'company_id',a->>'child',a->>'branch_id',a->>'patient_id',
    a->>'staff_id',a->>'category_id',null,null,35,145);
  foreach assessment in array array[a->>'wrong_unit',a->>'other_branch_weight',b->>'weight',a->>'height'] loop
    perform pg_temp.expect_rejection(format(assessment_format,a->>'company_id',a->>'child',a->>'branch_id',a->>'patient_id',
      a->>'staff_id',a->>'category_id',assessment,null,null,null),'invalid canonical child weight');
  end loop;
  perform pg_temp.expect_rejection(format(assessment_format,a->>'company_id',a->>'child',a->>'branch_id',a->>'patient_id',
    a->>'staff_id',a->>'category_id',a->>'weight',null,36,null),'invalid canonical child weight');
  perform pg_temp.expect_rejection(format('delete from lc_private.care_vital_observations where id=%L',a->>'weight'),
    'municipal_child_weight_observation_fk');

  perform pg_temp.expect_rejection(format('update lc_private.municipal_ace_assignments set validity=daterange(current_date-30,current_date+1) where company_id=%L',a->>'company_id'),
    'incompatible ACE');
  perform pg_temp.expect_rejection(format('update lc_private.municipal_acs_assignments set branch_id=%L where company_id=%L',a->>'sister',a->>'company_id'),
    'incompatible ACS');
  perform pg_temp.expect_rejection(format('update lc_private.municipal_acs_assignments set team_id=%L where company_id=%L',b->>'team',a->>'company_id'),
    'incompatible ACS');
  update lc_private.municipal_territorial_teams set team_kind='primary_care' where id=(a->>'team')::uuid;
  update lc_private.municipal_acs_assignments set act_ref='ficticia corrigida' where company_id=(a->>'company_id')::uuid;
  perform pg_temp.expect_rejection(format('update lc_private.municipal_ace_assignments set act_ref=''ficticia'' where company_id=%L',a->>'company_id'),
    'incompatible ACE');

  execute format(offer_format,a->>'company_id',a->>'branch_id',a->>'service',a->>'category_id',a->>'specialty');
  perform pg_temp.expect_rejection(format(offer_format,a->>'company_id',a->>'sister',a->>'service',a->>'category_id',a->>'specialty'),
    'inactive specialty offering service');
  perform pg_temp.expect_rejection(format(offer_format,a->>'company_id',a->>'branch_id',b->>'service',a->>'category_id',a->>'specialty'),
    'inactive specialty offering service');

  opening:=format('insert into lc_private.municipal_specialty_cases
    (company_id,offering_id,branch_id,category_id,specialty_id,patient_id,citizen_id,staff_id,origin_enrollment_id,event_key,opened_on,reason)
    select company_id,id,branch_id,category_id,specialty_id,%L,%L,%L,%L,gen_random_uuid(),%L,''ficticia''
    from lc_private.municipal_specialty_offerings where (company_id,service_id)=(%L,%L)',
    a->>'patient_id',a->>'citizen_id',a->>'staff_id',a->>'enrollment',a->>'d',a->>'company_id',a->>'service');
  execute opening||' returning id' into specialty_case;
  update public.branch_services set active=false where (company_id,branch_id,service_id)=
    ((a->>'company_id')::uuid,(a->>'branch_id')::uuid,(a->>'service')::uuid);
  perform pg_temp.expect_rejection(opening,'inactive specialty opening service');
  insert into lc_private.municipal_specialty_events(company_id,case_id,branch_id,patient_id,category_id,specialty_id,staff_id,event_key,event_kind,event_at,notes)
  select company_id,id,branch_id,patient_id,category_id,specialty_id,staff_id,gen_random_uuid(),'closure',now(),'ficticia'
  from lc_private.municipal_specialty_cases where id=specialty_case;

  execute format(execution_format,'nutrition',null,plan);
  perform pg_temp.expect_rejection(format(execution_format,'oral_health',plan,plan),'invalid school action plan');
  perform pg_temp.expect_rejection(format(execution_format,'nutrition',b->>'plan',plan),'invalid school action plan');
  execute format(execution_format,'nutrition',plan,plan);
  perform pg_temp.expect_rejection(format(execution_format,'nutrition',plan,plan),'municipal_school_action_execution_idx');
end
$$;

set local role authenticated;
do $$
begin
  perform count(*) from lc_private.municipal_child_assessments;
  raise exception 'authenticated unexpectedly read child assessments';
exception when insufficient_privilege then null;
end
$$;
reset role;

rollback;
do $$
begin
  if exists (select from public.companies where name in ('Empresa ficticia A','Empresa ficticia B'))
     or exists (select from lc_private.municipalities where ibge_code='0000000') then
    raise exception 'fictitious records survived rollback';
  end if;
end
$$;
