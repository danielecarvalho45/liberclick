-- Load the 088 fixture and the 085 and 095 helper functions in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.dossier_link(f jsonb,facility_id uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_sus_authorization_links(company_id,regulation_id,sus_request_id,
  branch_id,patient_id,kind,actor_staff_id,recorded_at,reason,oncology_diagnosis_assessment_id,oncology_facility_designation_id)
 values((f->>'company_id')::uuid,(f->>'designated_request')::uuid,(f->>'apac')::uuid,(f->>'sister')::uuid,
  (f->>'patient_id')::uuid,'APAC',(f->>'staff_id')::uuid,clock_timestamp(),'Fictícia',(f->>'diagnosis')::uuid,facility_id)
 returning id
$$;

do $$
declare
 a jsonb;
 b jsonb;
 co uuid;
 unit_id uuid;
 other_unit uuid;
 actor uuid;
 facility uuid;
 other_facility uuid;
 link_id uuid;
 previous_link uuid;
 requirement_id uuid;
 evidence_id uuid;
 today date:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
begin
 insert into lc_private.health_diagnosis_codes values('fixture-095','FICTICIO','Fictícia');
 insert into lc_private.sus_competences(competence,source_ref) values(date '2000-01-01','Fictícia');
 insert into lc_private.sus_procedures values(date '2000-01-01','0000000095','Fictício');
 a:=pg_temp.apac_fixture(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture(
  (select fixture from screening_fixtures where label='A'))),'0001020');
 b:=pg_temp.apac_fixture(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture(
  (select fixture from screening_fixtures where label='B'))),'0001021');
 co:=(a->>'company_id')::uuid;
 unit_id:=(a->>'sister')::uuid;
 other_unit:=(a->>'branch_id')::uuid;
 actor:=(a->>'staff_id')::uuid;
 insert into lc_private.sus_facilities(company_id,branch_id,cnes) values(co,other_unit,'0001022');
 insert into lc_private.municipal_oncology_facility_designations(company_id,recording_branch_id,facility_company_id,
  facility_branch_id,designation_kind,official_act_ref,validity,recorded_by_staff_id)
 values(co,unit_id,co,unit_id,'UNACON','Fictícia',daterange(today-1,null),actor) returning id into facility;
 insert into lc_private.municipal_oncology_facility_designations(company_id,recording_branch_id,facility_company_id,
  facility_branch_id,designation_kind,official_act_ref,validity,recorded_by_staff_id)
 values(co,unit_id,co,other_unit,'CACON','Fictícia',daterange(today-1,null),actor) returning id into other_facility;

 begin
  perform pg_temp.dossier_link(a,other_facility);
  raise exception 'other facility accepted';
 exception when check_violation then
  if position('same local facility' in sqlerrm)=0 then raise; end if;
 end;
 begin
  perform pg_temp.dossier_link(b,facility);
  raise exception 'cross-company facility accepted';
 exception when check_violation then
  if position('same local facility' in sqlerrm)=0 then raise; end if;
 end;

 link_id:=pg_temp.dossier_link(a,facility);
 previous_link:=pg_temp.apac_link(b,(b->>'diagnosis')::uuid);
 if not exists(select from lc_private.municipal_oncology_apac_dossier v where v.authorization_link_id=link_id
    and v.document_status='no_requirements_registered' and v.facility_evidence_status='documented')
  or not exists(select from lc_private.municipal_oncology_apac_dossier v where v.authorization_link_id=previous_link
    and v.facility_evidence_status='not_linked')
 then raise exception 'new or legacy dossier projection failed'; end if;

 insert into lc_private.municipal_sus_document_requirements(company_id,link_id,document_code,rule_ref,actor_staff_id,recorded_at)
 values(co,link_id,'FICTICIO','Fictícia',actor,clock_timestamp()) returning id into requirement_id;
 insert into lc_private.municipal_sus_document_evidence(company_id,link_id,requirement_id,version_no,
  document_hash,opaque_reference,actor_staff_id,recorded_at,signature_claim)
 values(co,link_id,requirement_id,1,repeat('1',64),gen_random_uuid(),actor,clock_timestamp(),'not_declared') returning id into evidence_id;
 insert into lc_private.municipal_sus_document_events(company_id,link_id,requirement_id,evidence_id,event_key,
  event_kind,reason,actor_staff_id,recorded_at)
 values(co,link_id,requirement_id,evidence_id,gen_random_uuid(),'returned','Fictícia',actor,clock_timestamp());
 if not exists(select from lc_private.municipal_oncology_apac_dossier v where v.authorization_link_id=link_id
  and v.document_status='requirements_pending' and v.required_documents=1 and v.accepted_documents=0)
 then raise exception 'returned document not pending'; end if;
 insert into lc_private.municipal_sus_document_evidence(company_id,link_id,requirement_id,version_no,
  document_hash,opaque_reference,actor_staff_id,recorded_at,signature_claim)
 values(co,link_id,requirement_id,2,repeat('2',64),gen_random_uuid(),actor,clock_timestamp(),'not_declared') returning id into evidence_id;
 insert into lc_private.municipal_sus_document_events(company_id,link_id,requirement_id,evidence_id,event_key,
  event_kind,reason,actor_staff_id,recorded_at)
 values(co,link_id,requirement_id,evidence_id,gen_random_uuid(),'accepted','Fictícia',actor,clock_timestamp());

 update lc_private.municipal_oncology_facility_designations
 set ended_on=today,end_act_ref='Fictícia',ended_by_staff_id=actor where id=facility;
 if not exists(select from lc_private.municipal_oncology_apac_dossier v where v.authorization_link_id=link_id
  and v.document_status='registered_requirements_accepted' and v.accepted_documents=1 and v.facility_evidence_status='review_required')
  or exists(select from lc_private.sus_authorization_decisions)
 then raise exception 'document acceptance or designation ending changed external decision state'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_apac_dossier;
 raise exception 'authenticated unexpectedly read APAC dossiers';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_apac_dossier) then raise exception 'fixtures survived rollback'; end if;
end
$$;
