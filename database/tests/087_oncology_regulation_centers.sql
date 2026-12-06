\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.designated_request(f jsonb,d uuid,extra jsonb default '{}')
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.municipal_regulation_requests
  (company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,service_id,
   modality,request_key,requested_at,clinical_justification,oncology_designation_id)
 select company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,service_id,
  modality,gen_random_uuid(),requested_at,'Fictícia',oncology_designation_id
 from jsonb_populate_record(null::lc_private.municipal_regulation_requests,
  (select to_jsonb(r) from lc_private.municipal_regulation_requests r where id=(f->>'regulation_id')::uuid)
  || jsonb_build_object('oncology_designation_id',d,'requested_at',clock_timestamp()) || extra)
 returning id into result;
 return result;
end
$$;

create function pg_temp.reject_oncology_intake(f jsonb,d uuid,p jsonb default '{}')
returns void language plpgsql as $$
begin
 perform pg_temp.designated_request(f,d,p);
 raise exception 'unexpected oncology intake';
exception when check_violation then
 if position('effective designation in the same unit' in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=(select fixture from screening_fixtures where label='A');
 b jsonb:=(select fixture from screening_fixtures where label='B');
 co uuid:=(a->>'company_id')::uuid; branch uuid:=(a->>'branch_id')::uuid;
 staff uuid:=(a->>'staff_id')::uuid; category uuid:=(a->>'category_id')::uuid;
 center uuid; other uuid; own uuid; future_id uuid; new_designation uuid;
 authority uuid; registration uuid; regulator uuid; intake uuid; requested timestamptz; historic_window tstzrange;
 initial_clock timestamptz:=clock_timestamp();
begin
 select center_id into center from lc_private.municipal_regulation_requests where id=(a->>'regulation_id')::uuid;
 select center_id into other from lc_private.municipal_regulation_requests where id=(b->>'regulation_id')::uuid;
 insert into lc_private.municipal_oncology_center_designations(company_id,center_id,branch_id,designated_by_staff_id,validity,approval_ref)
 values(co,center,branch,staff,tstzrange(initial_clock-interval '1 hour',initial_clock+interval '4 hours'),'Fictícia')
 returning id into own;
 insert into lc_private.municipal_oncology_center_designations(company_id,center_id,branch_id,designated_by_staff_id,validity,approval_ref)
 values(co,center,branch,staff,tstzrange(initial_clock+interval '1 day',initial_clock+interval '2 days'),'Fictícia')
 returning id into future_id;
 if (select status from lc_private.municipal_oncology_regulation_centers_status where designation_id=own)
    is distinct from 'effective'
 or (select status from lc_private.municipal_oncology_regulation_centers_status where designation_id=future_id)
    is distinct from 'scheduled' then raise exception 'incorrect designation projection'; end if;
 begin
  insert into lc_private.municipal_oncology_center_designations(company_id,center_id,branch_id,designated_by_staff_id,validity,approval_ref)
  values(co,center,branch,staff,tstzrange(initial_clock,initial_clock+interval '1 hour'),'Fictícia');
  raise exception 'overlapping designation accepted';
 exception when exclusion_violation then null; end;

 perform pg_temp.reject_oncology_intake(b,own);
 perform pg_temp.reject_oncology_intake(a,own,jsonb_build_object('center_id',other));
 perform pg_temp.reject_oncology_intake(a,own,jsonb_build_object('requesting_branch_id',a->'sister'));
 perform pg_temp.reject_oncology_intake(a,own,'{"modality":"ambulatory"}');
 perform pg_temp.reject_oncology_intake(a,future_id);
 perform pg_temp.reject_oncology_intake(a,own,jsonb_build_object('requested_at',initial_clock-interval '1 hour'));
 update lc_private.municipal_regulation_centers set active=false where (company_id,id)=(co,center);
 perform pg_temp.reject_oncology_intake(a,own);
 update lc_private.municipal_regulation_centers set active=true where (company_id,id)=(co,center);
 intake:=pg_temp.designated_request(a,own);
 select requested_at into requested from lc_private.municipal_regulation_requests where id=intake;
 begin
  update lc_private.municipal_regulation_requests set oncology_designation_id=own where id=(a->>'regulation_id')::uuid;
  raise exception 'retroactive designation accepted';
 exception when check_violation then
  if position('request history is immutable' in sqlerrm)=0 then raise; end if;
 end;

 insert into lc_private.health_registration_authorities(company_id,code,name,jurisdiction)
 values(co,'CRM','Identificação fictícia','SP') returning id into authority;
 insert into lc_private.health_professional_registrations(company_id,staff_id,category_id,authority_id,
  registration_number,verification_status,verified_at)
 values(co,staff,category,authority,'FICTICIO','verified',now()-interval '1 day') returning id into registration;
 insert into lc_private.municipal_regulators(company_id,center_id,branch_id,staff_id,category_id,registration_id,validity,appointment_ref)
 values(co,center,branch,staff,category,registration,daterange(current_date-2,current_date+5),'Fictícia')
 returning id into regulator;
 historic_window:=tstzrange(requested,requested+interval '30 min');
 insert into lc_private.municipal_regulation_assignments(company_id,request_id,center_id,regulator_id,assigned_by,assignment_window,reason)
 values(co,intake,center,regulator,staff,historic_window,'Fictícia');
 begin
  insert into lc_private.municipal_regulation_assignments(company_id,request_id,center_id,regulator_id,assigned_by,assignment_window,reason)
  values(co,intake,center,regulator,staff,tstzrange(requested+interval '3 hours',requested+interval '5 hours'),'Fictícia');
  raise exception 'assignment outside designation accepted';
 exception when check_violation then
  if position('contained window' in sqlerrm)=0 then raise; end if;
 end;

 update lc_private.municipal_oncology_center_designations set revoked_by_staff_id=staff,revocation_ref='Fictícia'
 where id=own;
 if (select status from lc_private.municipal_oncology_regulation_centers_status where designation_id=own)
    is distinct from 'revoked' then raise exception 'revocation missing'; end if;
 perform pg_temp.reject_oncology_intake(a,own);
 if not exists(select from lc_private.municipal_regulation_assignments where request_id=intake and assignment_window=historic_window)
 or not exists(select from lc_private.municipal_regulation_requests where id=intake and oncology_designation_id=own) then
  raise exception 'revocation removed history';
 end if;
 begin
  update lc_private.municipal_oncology_center_designations set approval_ref='editada' where id=own;
  raise exception 'designation was rewritten';
 exception when check_violation then
  if position('designation history is immutable' in sqlerrm)=0 then raise; end if;
 end;
 insert into lc_private.municipal_oncology_center_designations(company_id,center_id,branch_id,designated_by_staff_id,validity,approval_ref)
 values(co,center,branch,staff,tstzrange(clock_timestamp(),initial_clock+interval '3 hours'),'Fictícia')
 returning id into new_designation;
 perform pg_temp.designated_request(a,new_designation);
 perform pg_temp.designated_request(a,null);
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_centers_status;
 raise exception 'authenticated unexpectedly read designation status';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
begin
 if exists(select from public.companies where name in ('Empresa fictícia A','Empresa fictícia B'))
  or exists(select from lc_private.municipal_oncology_center_designations) then
  raise exception 'fixtures survived rollback';
 end if;
end
$$;
