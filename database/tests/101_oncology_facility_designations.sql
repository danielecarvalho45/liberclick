\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.facility_designation(f jsonb,c uuid,u uuid,credential uuid,kind text,dates daterange)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_facility_designations
  (company_id,recording_branch_id,facility_company_id,facility_branch_id,provider_credential_id,
   designation_kind,official_act_ref,validity,recorded_by_staff_id)
 values((f->>'company_id')::uuid,(f->>'sister')::uuid,c,u,credential,kind,'FICTICIO',dates,(f->>'staff_id')::uuid)
 returning id
$$;

create temporary table facility_fixture_101(a jsonb,b jsonb,local_id uuid,external_id uuid,credential uuid);
do $$
declare
 a jsonb:=(select fixture from screening_fixtures where label='A');
 b jsonb:=(select fixture from screening_fixtures where label='B');
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 partner uuid:=(b->>'company_id')::uuid;
 partner_unit uuid:=(b->>'sister')::uuid;
 actor uuid:=(a->>'staff_id')::uuid;
 today date:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
 relationship uuid;
 credential uuid;
 local_id uuid;
 external_id uuid;
begin
 insert into lc_private.sus_facilities(company_id,branch_id,cnes)
 values(co,unit_id,'0001010'),(partner,partner_unit,'0001011');
 insert into lc_private.municipal_institutional_links(company_id,partner_company_id,relationship_kind,status)
 values(co,partner,'provider','active') returning id into relationship;
 insert into lc_private.municipal_provider_credentials(company_id,link_id,partner_company_id,partner_branch_id,
  credential_ref,valid_from,valid_until)
 values(co,relationship,partner,partner_unit,'Fictícia',today-1,today+2) returning id into credential;
 insert into lc_private.municipal_provider_events(company_id,credential_id,branch_id,actor_staff_id,status,justification,evidence_ref)
 values(co,credential,unit_id,actor,'approved','Fictícia',gen_random_uuid());

 begin
  perform pg_temp.facility_designation(a,partner,(b->>'branch_id')::uuid,credential,'CACON',daterange(today,null));
  raise exception 'mis-scoped credential accepted';
 exception when check_violation then
  if position('exact institutional credential' in sqlerrm)=0 then raise; end if;
 end;
 begin
  perform pg_temp.facility_designation(a||jsonb_build_object('staff_id',b->'staff_id'),co,unit_id,null,'UNACON',daterange(today,null));
  raise exception 'cross-company actor accepted';
 exception when check_violation then
  if position('active actor in the recording unit' in sqlerrm)=0 then raise; end if;
 end;

 local_id:=pg_temp.facility_designation(a,co,unit_id,null,'UNACON',daterange(today-1,null));
 external_id:=pg_temp.facility_designation(a,partner,partner_unit,credential,'CACON',daterange(today,null));
 begin
  perform pg_temp.facility_designation(a,co,unit_id,null,'CACON',daterange(today+1,null));
  raise exception 'overlapping act accepted';
 exception when exclusion_violation then null;
 end;
 begin
  update lc_private.municipal_oncology_facility_designations set official_act_ref='TROCADO' where id=local_id;
  raise exception 'original act was changed';
 exception when check_violation then
  if position('history is immutable' in sqlerrm)=0 then raise; end if;
 end;
 insert into facility_fixture_101 values(a,b,local_id,external_id,credential);
end
$$;

do $$
declare
 f facility_fixture_101%rowtype;
 today date:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
 future_id uuid;
begin
 select * into f from facility_fixture_101;
 if not exists(select from lc_private.municipal_oncology_facility_designation_status where id=f.local_id
   and designation_kind='UNACON' and document_status='effective' and network_status='local_unit_active')
  or not exists(select from lc_private.municipal_oncology_facility_designation_status where id=f.external_id
   and designation_kind='CACON' and document_status='effective' and network_status='provider_credential_current')
 then raise exception 'documented designations not projected'; end if;

 update lc_private.municipal_oncology_facility_designations
 set ended_on=today,end_act_ref='FICTICIO-ENCERRAMENTO',ended_by_staff_id=(f.a->>'staff_id')::uuid
 where id=f.local_id;
 future_id:=pg_temp.facility_designation(f.a,(f.a->>'company_id')::uuid,(f.a->>'sister')::uuid,
  null,'CACON',daterange(today+1,null));
 if not exists(select from lc_private.municipal_oncology_facility_designation_status where id=f.local_id
   and document_status='ended' and upper_inf(validity) and upper(effective_validity)=today)
  or not exists(select from lc_private.municipal_oncology_facility_designation_status where id=future_id and document_status='scheduled')
 then raise exception 'ending or later designation not represented'; end if;

 insert into lc_private.municipal_provider_events(company_id,credential_id,branch_id,actor_staff_id,status,justification,recorded_at)
 values((f.a->>'company_id')::uuid,f.credential,(f.a->>'sister')::uuid,(f.a->>'staff_id')::uuid,
  'suspended','Fictícia',clock_timestamp());
end
$$;

do $$
begin
 if not exists(select from lc_private.municipal_oncology_facility_designation_status s
  join facility_fixture_101 f on f.external_id=s.id
  where s.document_status='effective' and s.network_status='provider_credential_unavailable')
 then raise exception 'provider suspension changed documentary status or left provider available'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_facility_designation_status;
 raise exception 'authenticated unexpectedly read facility designations';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_facility_designations) then raise exception 'fixtures survived rollback'; end if;
end
$$;
