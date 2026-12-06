-- Run on an empty disposable database with the 088 fixture and 085 assessment helpers.
\set ON_ERROR_STOP on
create function pg_temp.apac_fixture(f jsonb,facility_code text)
returns jsonb language plpgsql as $$
declare
 diagnosis uuid;
 confirmed uuid;
 source uuid;
 demand uuid;
 q uuid;
 req uuid;
 item uuid;
begin
 perform pg_temp.queue_event(f,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',f->'designated_request'));
 confirmed:=pg_temp.queue_event(f,'diagnosis_confirmed',clock_timestamp(),
  jsonb_build_object('clinical_entry_id',f->'clinical_condition','related_event_id',f->'report'));
 f:=f||jsonb_build_object('t',clock_timestamp());
 source:=pg_temp.assessment_entry(f,'condition',0);
 diagnosis:=pg_temp.assessment_event(f,'diagnostic_classification_recorded',0,jsonb_build_object(
  'clinical_entry_id',source,'assessment_anchor_id',confirmed,'diagnosis_version','fixture-095','diagnosis_code','FICTICIO'));
 insert into lc_private.municipal_regulation_demand_items(company_id,request_id,item_key,demand_kind,
  lab_test_id,sus_competence,sus_procedure_code,quantity,clinical_detail,recorded_at)
 values((f->>'company_id')::uuid,(f->>'designated_request')::uuid,gen_random_uuid(),'laboratory',
  (f->>'test_id')::uuid,date '2000-01-01','0000000095',2,'Fictícia',clock_timestamp()) returning id into demand;
 q:=pg_temp.enroll_oncology(f,demand,confirmed);
 insert into lc_private.sus_facilities(company_id,branch_id,cnes)
 values((f->>'company_id')::uuid,(f->>'sister')::uuid,facility_code);
 insert into lc_private.sus_authorization_requests(company_id,branch_id,patient_id,kind,staff_id,category_id,
 diagnosis_version,diagnosis_code,requested_at,clinical_justification)
 values((f->>'company_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,'APAC',(f->>'staff_id')::uuid,
  (f->>'category_id')::uuid,'fixture-095','FICTICIO',clock_timestamp(),'Fictícia') returning id into req;
 insert into lc_private.sus_authorization_items(company_id,branch_id,patient_id,kind,request_id,competence,
  procedure_code,requested_quantity)
 values((f->>'company_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,'APAC',req,date '2000-01-01',
  '0000000095',2) returning id into item;
 return f||jsonb_build_object('diagnosis',diagnosis,'diagnosis_source',source,'queue',q,
                               'apac',req,'apac_item',item,'demand',demand);
end
$$;

create function pg_temp.apac_link(f jsonb,assessment_id uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_sus_authorization_links(company_id,regulation_id,sus_request_id,
  branch_id,patient_id,kind,actor_staff_id,recorded_at,reason,oncology_diagnosis_assessment_id)
 values((f->>'company_id')::uuid,(f->>'designated_request')::uuid,(f->>'apac')::uuid,(f->>'sister')::uuid,
  (f->>'patient_id')::uuid,'APAC',(f->>'staff_id')::uuid,clock_timestamp(),'Fictícia',assessment_id)
 returning id
$$;

create function pg_temp.reject_apac_link(f jsonb,assessment_id uuid)
returns void language plpgsql as $$
begin
 perform pg_temp.apac_link(f,assessment_id);
 raise exception 'unexpected oncology APAC acceptance';
exception when check_violation then
 if position('current matching diagnosis, open case and same-unit referral' in sqlerrm)=0 then raise; end if;
end
$$;

create temporary table fixture_095(a jsonb,b jsonb);
do $$
declare
 a jsonb;
 b jsonb;
 l uuid;
begin
 insert into lc_private.health_diagnosis_codes values('fixture-095','FICTICIO','Fictícia');
 insert into lc_private.sus_competences(competence,source_ref) values(date '2000-01-01','Fictícia');
 insert into lc_private.sus_procedures values(date '2000-01-01','0000000095','Fictício');
 a:=pg_temp.apac_fixture(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture(
  (select fixture from screening_fixtures where label='A'))),'0000950');
 b:=pg_temp.apac_fixture(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture(
  (select fixture from screening_fixtures where label='B'))),'0000951');
 perform pg_temp.reject_apac_link(a,null);
 perform pg_temp.reject_apac_link(a,(b->>'diagnosis')::uuid);
 perform pg_temp.reject_apac_link(a,(a->>'suspicion')::uuid);
 l:=pg_temp.apac_link(a,(a->>'diagnosis')::uuid);
 insert into lc_private.municipal_sus_authorization_item_links(company_id,link_id,regulation_id,sus_request_id,
  demand_id,sus_item_id,recorded_at)
 values((a->>'company_id')::uuid,l,(a->>'designated_request')::uuid,(a->>'apac')::uuid,
  (a->>'demand')::uuid,(a->>'apac_item')::uuid,clock_timestamp());
 perform pg_temp.apac_link(b,(b->>'diagnosis')::uuid);
 insert into fixture_095 values(a,b);
end
$$;

do $$
declare
 a jsonb:=(select f.a from fixture_095 f);
 decision_id uuid;
 today date:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
begin
 if (select count(*) from lc_private.municipal_oncology_apac_status)<>1
  or not exists(select from lc_private.municipal_oncology_apac_status v
  where v.entry_id=(a->>'queue')::uuid and v.authorization_status='awaiting_decision')
 then raise exception 'missing scoped pending APAC item'; end if;
 insert into lc_private.sus_authorization_decisions(company_id,branch_id,patient_id,kind,request_id,decision,official_number,
  authority_ref,decided_at,valid_from,valid_until)
 values((a->>'company_id')::uuid,(a->>'sister')::uuid,(a->>'patient_id')::uuid,'APAC',(a->>'apac')::uuid,
  'approved','FICTICIO','Fictícia',clock_timestamp(),today,today+1) returning id into decision_id;
 insert into lc_private.sus_authorized_items(company_id,branch_id,patient_id,kind,request_id,decision_id,item_id,
  competence,procedure_code,authorized_quantity,requested_quantity_snapshot)
 values((a->>'company_id')::uuid,(a->>'sister')::uuid,(a->>'patient_id')::uuid,'APAC',(a->>'apac')::uuid,
  decision_id,(a->>'apac_item')::uuid,date '2000-01-01','0000000095',1,2);
end
$$;

do $$
declare a jsonb:=(select f.a from fixture_095 f);
begin
 if not exists(select from lc_private.municipal_oncology_apac_status v where v.entry_id=(a->>'queue')::uuid
  and v.authorization_status='partial_item_authorization_recorded' and v.authorized_quantity=1)
 then raise exception 'partial APAC authorization not reflected'; end if;
 insert into lc_private.sus_authorization_decisions(company_id,branch_id,patient_id,kind,request_id,decision,
  authority_ref,decided_at)
 values((a->>'company_id')::uuid,(a->>'sister')::uuid,(a->>'patient_id')::uuid,'APAC',(a->>'apac')::uuid,
  'revoked','Fictícia',clock_timestamp());
end
$$;

do $$
declare a jsonb:=(select f.a from fixture_095 f);
begin
 if not exists(select from lc_private.municipal_oncology_apac_status where entry_id=(a->>'queue')::uuid
  and authorization_status='revoked' and authorized_quantity is null)
 then raise exception 'revocation not reflected'; end if;
 perform pg_temp.assessment_entry(a,'condition',0,(a->>'diagnosis_source')::uuid);
 if not exists(select from lc_private.municipal_oncology_apac_status where entry_id=(a->>'queue')::uuid
  and authorization_status='diagnosis_review_required' and oncology_diagnosis_assessment_id=(a->>'diagnosis')::uuid)
 then raise exception 'clinical correction did not preserve and flag the link'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_apac_status;
 raise exception 'authenticated unexpectedly read oncology APAC';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_apac_status) then raise exception 'fixtures survived rollback'; end if;
end
$$;
