\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.expect_screening_error(f jsonb, kind text, minutes integer, extra jsonb)
returns void language plpgsql as $$
begin
  perform pg_temp.screening_event(f,kind,minutes,extra);
  raise exception 'unexpected acceptance: % at %',kind,minutes;
exception when check_violation or foreign_key_violation or unique_violation then
  null;
end
$$;

do $$
declare
  a jsonb := (select fixture from screening_fixtures where label='A');
  b jsonb := (select fixture from screening_fixtures where label='B');
  cycle uuid; review uuid; successor uuid; first_case uuid := (a->>'case_id')::uuid;
  t timestamptz := (a->>'t')::timestamptz;
begin
  perform pg_temp.screening_event(a,'invited',1);
  perform pg_temp.screening_event(a,'accepted',2);
  perform pg_temp.screening_event(a,'declined',2);
  perform pg_temp.expect_screening_error(a,'exam_requested',3,jsonb_build_object('lab_item_id',a->'lab_item_id'));
  perform pg_temp.screening_event(a,'invited',2);
  perform pg_temp.screening_event(a,'accepted',2);
  perform pg_temp.expect_screening_error(a,'exam_requested',3,jsonb_build_object('lab_item_id',b->'lab_item_id'));
  perform pg_temp.expect_screening_error(a,'exam_requested',3,jsonb_build_object('imaging_item_id',a->'imaging_item_id'));
  cycle:=pg_temp.screening_event(a,'exam_requested',3,jsonb_build_object('lab_item_id',a->'lab_item_id'));
  perform pg_temp.expect_screening_error(a,'exam_requested',3,jsonb_build_object('lab_item_id',a->'other_item'));
  perform pg_temp.expect_screening_error(b,'exam_completed',4,jsonb_build_object('cycle_id',cycle,'lab_sample_id',a->'lab_sample_id'));
  perform pg_temp.expect_screening_error(a,'exam_completed',4,jsonb_build_object('cycle_id',cycle,'lab_sample_id',b->'lab_sample_id'));
  perform pg_temp.screening_event(a,'exam_completed',4,jsonb_build_object('cycle_id',cycle,'lab_sample_id',a->'lab_sample_id'));
  perform pg_temp.expect_screening_error(a,'result_reviewed',6,jsonb_build_object('cycle_id',cycle,'lab_report_id',a->'lab_report_id','result_class','abnormal'));
  insert into lc_private.lab_report_validations(company_id,branch_id,patient_id,request_id,test_id,item_id,report_id,staff_id,category_id,validated_at)
  select company_id,branch_id,patient_id,request_id,test_id,item_id,id,staff_id,category_id,created_at
  from lc_private.lab_reports where id in ((a->>'lab_report_id')::uuid,(a->>'newer_report')::uuid);
  review:=pg_temp.screening_event(a,'result_reviewed',6,jsonb_build_object('cycle_id',cycle,'lab_report_id',a->'lab_report_id','result_class','abnormal'));
  perform pg_temp.expect_screening_error(a,'investigation_referred',9,jsonb_build_object('cycle_id',cycle,'review_id',review,'regulation_id',a->'regulation_id'));
  review:=pg_temp.screening_event(a,'result_reviewed',8,jsonb_build_object('cycle_id',cycle,'lab_report_id',a->'newer_report','result_class','abnormal'));
  perform pg_temp.expect_screening_error(a,'investigation_referred',10,jsonb_build_object('cycle_id',cycle,'review_id',review,'regulation_id',b->'regulation_id'));
  perform pg_temp.expect_screening_error(a,'investigation_referred',10,jsonb_build_object('cycle_id',cycle,'review_id',review,'regulation_id',a->'other_regulation'));
  perform pg_temp.expect_screening_error(a,'investigation_referred',10,jsonb_build_object('cycle_id',cycle,'review_id',review,'oncology_case_id',a->'oncology_case_id'));
  perform pg_temp.screening_event(a,'investigation_referred',10,jsonb_build_object('cycle_id',cycle,'review_id',review,
    'regulation_id',a->'regulation_id','oncology_case_id',a->'oncology_case_id'));
  cycle:=pg_temp.screening_event(a,'exam_requested',11,jsonb_build_object('lab_item_id',a->'other_item'));
  perform pg_temp.expect_screening_error(a,'exam_completed',12,jsonb_build_object('cycle_id',cycle,'lab_sample_id',a->'lab_sample_id'));
  perform pg_temp.expect_screening_error(a,'investigation_referred',12,jsonb_build_object('cycle_id',cycle,'review_id',review,'regulation_id',a->'regulation_id'));
  perform pg_temp.screening_event(a,'exam_cancelled',12,jsonb_build_object('cycle_id',cycle));

  begin
    insert into lc_private.municipal_oncology_screening_cases
      (company_id,protocol_id,citizen_id,patient_id,branch_id,staff_id,category_id,event_key,assessed_at,eligibility,assessment_notes)
    select company_id,protocol_id,citizen_id,patient_id,(a->>'sister')::uuid,staff_id,category_id,gen_random_uuid(),t,
      'eligible','Ficticia' from lc_private.municipal_oncology_screening_cases where id=first_case;
    raise exception 'duplicate initial episode was accepted';
  exception when unique_violation then null;
  end;
  perform pg_temp.screening_event(a,'closed',13);
  perform pg_temp.expect_screening_error(a,'outreach',14,'{}');

  insert into lc_private.municipal_oncology_screening_cases
    (company_id,protocol_id,citizen_id,patient_id,branch_id,staff_id,category_id,event_key,assessed_at,
     eligibility,assessment_notes,previous_case_id)
  select company_id,protocol_id,citizen_id,patient_id,(a->>'sister')::uuid,staff_id,category_id,gen_random_uuid(),
    t+interval '20 min','needs_review','Ficticia',id from lc_private.municipal_oncology_screening_cases
    where id=first_case returning id into successor;
  a:=a||jsonb_build_object('case_id',successor,'branch_id',a->'sister');
  perform pg_temp.expect_screening_error(a,'invited',21,'{}');
  perform pg_temp.screening_event(a,'eligibility_reassessed',21,'{"revised_eligibility":"eligible"}');
  perform pg_temp.screening_event(a,'invited',21);
  perform pg_temp.screening_event(a,'accepted',22);
  cycle:=pg_temp.screening_event(a,'exam_requested',23,jsonb_build_object('imaging_item_id',a->'imaging_item_id'));
  perform pg_temp.expect_screening_error(a,'exam_completed',24,jsonb_build_object('cycle_id',cycle,'imaging_acquisition_id',b->'imaging_acquisition_id'));
  perform pg_temp.screening_event(a,'exam_completed',24,jsonb_build_object('cycle_id',cycle,'imaging_acquisition_id',a->'imaging_acquisition_id'));
  perform pg_temp.screening_event(a,'result_reviewed',26,jsonb_build_object('cycle_id',cycle,
    'imaging_report_id',a->'imaging_report_id','result_class','no_abnormality_reported'));
  cycle:=pg_temp.screening_event(a,'exam_requested',34,jsonb_build_object('external_exam_ref',gen_random_uuid()));
  perform pg_temp.screening_event(a,'exam_completed',36,jsonb_build_object('cycle_id',cycle,'encounter_id',a->'encounter_id'));
  perform pg_temp.screening_event(a,'result_reviewed',37,jsonb_build_object('cycle_id',cycle,'encounter_id',a->'encounter_id',
    'external_report_ref',gen_random_uuid(),'result_class','no_abnormality_reported'));
  perform pg_temp.screening_event(b,'outreach',1);
  if (select count(*) from lc_private.municipal_oncology_screening_cases)<>3 then
    raise exception 'expected two tenants and three episodes';
  end if;
end
$$;

set local role authenticated;
do $$
begin
  perform count(*) from lc_private.municipal_oncology_screening_cases;
  raise exception 'authenticated unexpectedly read screening cases';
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
