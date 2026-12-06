-- Load the 088 fixture preamble in the same transaction on an empty disposable database.
\set ON_ERROR_STOP on
create function pg_temp.external_reference(f jsonb,queue_id uuid,offer_id uuid,kind text,auth_out uuid,auth_in uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,recorded_at,notes,regulation_reference_queue_id,regulation_reference_offer_id,
  external_route_kind,external_route_reference,external_route_outbound_id,external_route_inbound_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'care_coordination',
  clock_timestamp(),clock_timestamp(),'Fictícia',queue_id,offer_id,kind,'FICTICIO-094',auth_out,auth_in)
 returning id
$$;

create function pg_temp.reject_external_reference(f jsonb,queue_id uuid,offer_id uuid,kind text,auth_out uuid,auth_in uuid)
returns void language plpgsql as $$
begin
 perform pg_temp.external_reference(f,queue_id,offer_id,kind,auth_out,auth_in);
 raise exception 'unexpected external reference acceptance';
exception when check_violation then
 if position('authorized provider offer' in sqlerrm)=0 then raise; end if;
end
$$;

create temporary table fixture_094 (
 a jsonb, company_id uuid, unit_id uuid, actor uuid, partner uuid, partner_unit uuid,
 credential uuid, local_service uuid, offer uuid, auth_out uuid, auth_in uuid,
 second_queue uuid, ref_id uuid, state_ref uuid
);
do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 partner uuid:=(b->>'company_id')::uuid;
 partner_unit uuid:=(b->>'sister')::uuid;
 actor uuid:=(a->>'staff_id')::uuid;
 today date:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
 institutional_id uuid;
 credential uuid;
 local_service uuid;
 partner_service uuid;
 center_id uuid;
 offer uuid;
 auth_out uuid;
 auth_in uuid;
 qa uuid;
 qb uuid;
 second_queue uuid;
 ref_id uuid;
begin
 select r.service_id,r.center_id into local_service,center_id from lc_private.municipal_regulation_requests r
 where r.id=(a->>'designated_request')::uuid;
 select r.service_id into partner_service from lc_private.municipal_regulation_requests r
 where r.id=(b->>'designated_request')::uuid;
 insert into lc_private.sus_facilities(company_id,branch_id,cnes) values(partner,partner_unit,'0000940');
 insert into public.branch_services(company_id,branch_id,service_id) values(partner,partner_unit,partner_service);
 insert into lc_private.municipal_institutional_links(company_id,partner_company_id,relationship_kind,status)
 values(co,partner,'provider','active') returning id into institutional_id;
 insert into lc_private.municipal_provider_credentials(company_id,link_id,partner_company_id,partner_branch_id,
  credential_ref,valid_from,valid_until)
 values(co,institutional_id,partner,partner_unit,'Fictícia',today-1,today+4) returning id into credential;
 insert into lc_private.municipal_provider_services(company_id,credential_id,partner_company_id,partner_branch_id,
  service_id,partner_service_id) values(co,credential,partner,partner_unit,local_service,partner_service);
 insert into lc_private.municipal_provider_events(company_id,credential_id,branch_id,actor_staff_id,status,justification,evidence_ref)
 values(co,credential,unit_id,actor,'approved','Fictícia',gen_random_uuid());
 insert into lc_private.municipal_regulation_offers(company_id,center_id,service_id,credential_id,period,
  capacity,unallocated,source_ref,recorded_at)
 values(co,center_id,local_service,credential,daterange(today,today+2),2,2,'Fictícia',clock_timestamp())
 returning id into offer;
 insert into lc_private.municipal_sharing_authorizations(company_id,credential_id,service_id,branch_id,issuer_staff_id,
  purpose,direction,legal_basis_ref,evidence_ref,justification,valid_from,valid_until)
 values(co,credential,local_service,unit_id,actor,'booking','municipality_to_provider','Fictícia',gen_random_uuid(),
  'Fictícia',now()-interval '1 hour',now()+interval '1 hour') returning id into auth_out;
 insert into lc_private.municipal_sharing_authorizations(company_id,credential_id,service_id,branch_id,issuer_staff_id,
  purpose,direction,legal_basis_ref,evidence_ref,justification,valid_from,valid_until)
 values(co,credential,local_service,unit_id,actor,'booking','provider_to_municipality','Fictícia',gen_random_uuid(),
  'Fictícia',now()-interval '1 hour',now()+interval '1 hour') returning id into auth_in;

 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 perform pg_temp.queue_event(b,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',b->'designated_request'));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,(a->>'suspicion')::uuid);
 qb:=pg_temp.enroll_oncology(b,(b->>'item')::uuid,(b->>'suspicion')::uuid);
 second_queue:=pg_temp.enroll_oncology(a,(a->>'spare')::uuid,(a->>'suspicion')::uuid);
 perform pg_temp.reject_external_reference(a,qb,offer,'intermunicipal',auth_out,auth_in);
 perform pg_temp.reject_external_reference(a,qa,offer,'intermunicipal',auth_in,auth_out);
 ref_id:=pg_temp.external_reference(a,qa,offer,'intermunicipal',auth_out,auth_in);
 insert into fixture_094 values(a,co,unit_id,actor,partner,partner_unit,credential,local_service,offer,
  auth_out,auth_in,second_queue,ref_id,null);
end
$$;

do $$
declare f fixture_094%rowtype;
 second_out uuid;
begin
 select * into f from fixture_094;
 if not exists(select from lc_private.municipal_oncology_external_regulation_references v
   where v.reference_event_id=f.ref_id and v.partner_company_id=f.partner and v.partner_branch_id=f.partner_unit
     and v.provider_route_currently_eligible)
  or exists(select from lc_private.municipal_oncology_regulation_references where reference_event_id=f.ref_id)
  or exists(select from lc_private.municipal_portal_referrals)
  or not exists(select from lc_private.municipal_regulation_offers where id=f.offer and unallocated=2)
 then raise exception 'external reference projection or scope failed'; end if;

 insert into lc_private.municipal_sharing_revocations(company_id,authorization_id,branch_id,actor_staff_id,justification)
 values(f.company_id,f.auth_out,f.unit_id,f.actor,'Fictícia');
 perform pg_temp.reject_external_reference(f.a,f.second_queue,f.offer,'state',f.auth_out,f.auth_in);
 if not exists(select from lc_private.municipal_oncology_external_regulation_references v
  where v.reference_event_id=f.ref_id and not v.provider_route_currently_eligible)
 then raise exception 'authorization revocation did not preserve history and block eligibility'; end if;

 insert into lc_private.municipal_sharing_authorizations(company_id,credential_id,service_id,branch_id,issuer_staff_id,
  purpose,direction,legal_basis_ref,evidence_ref,justification,valid_from,valid_until)
 values(f.company_id,f.credential,f.local_service,f.unit_id,f.actor,'booking','municipality_to_provider','Fictícia',gen_random_uuid(),
  'Fictícia',now()-interval '1 hour',now()+interval '1 hour') returning id into second_out;
 update fixture_094 set state_ref=pg_temp.external_reference(f.a,f.second_queue,f.offer,'state',second_out,f.auth_in);
end
$$;
do $$
begin
 if not exists(select from lc_private.municipal_oncology_external_regulation_references v
  join fixture_094 f on v.reference_event_id=f.state_ref
  where v.external_route_kind='state' and v.provider_route_currently_eligible)
 then raise exception 'declared state route missing'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_external_regulation_references;
 raise exception 'authenticated unexpectedly read external references';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_external_regulation_references) then
  raise exception 'fixtures survived rollback';
 end if;
end
$$;
