-- Load in an isolated test database or inside a transaction that will be rolled back.
create function pg_temp.screening_fixture(label text) returns jsonb language plpgsql as $$
declare
  company uuid; unit uuid; sister uuid; person uuid; patient uuid; record uuid;
  citizen uuid; actor uuid; category uuid; protocol uuid; screening_case uuid;
  lab_test uuid; analyte uuid; lab_request uuid; lab_item uuid; other_item uuid;
  sample uuid; report uuid; newer_report uuid; modality uuid; exam uuid; equipment uuid;
  img_request uuid; img_item uuid; acquisition uuid; img_report uuid; encounter uuid;
  center uuid; service uuid; regulation uuid; other_regulation uuid; oncology_case uuid;
  t timestamptz := now()-interval '1 day';
begin
  insert into public.companies(name) values (label) returning id into company;
  insert into public.branches(company_id,name) values (company,'Principal') returning id into unit;
  insert into public.branches(company_id,name) values (company,'Secundaria') returning id into sister;
  insert into lc_private.municipal_health_authorities(company_id,municipality_id,name)
  values (company,(select id from lc_private.municipalities where ibge_code='0000000'),label);
  insert into lc_private.municipal_health_units(company_id,branch_id,unit_kind)
  values (company,unit,'fixture'),(company,sister,'fixture');
  insert into public.staff(company_id,display_name) values(company,'Equipe ficticia') returning id into actor;
  insert into public.staff_branches(company_id,branch_id,staff_id)
  values (company,unit,actor),(company,sister,actor);
  insert into lc_private.health_professional_categories(company_id,name)
  values(company,'Categoria ficticia') returning id into category;
  insert into lc_private.health_staff_categories(company_id,staff_id,category_id)
  values(company,actor,category);
  insert into public.customers(company_id,display_name) values(company,'Pessoa ficticia') returning id into person;
  insert into public.customer_branches(company_id,branch_id,customer_id)
  values(company,unit,person),(company,sister,person);
  insert into lc_private.clinical_patients(company_id,customer_id,patient_number)
  values(company,person,'fixture') returning id into patient;
  insert into lc_private.clinical_patient_branches(company_id,branch_id,patient_id,customer_id)
  values(company,unit,patient,person),(company,sister,patient,person);
  insert into lc_private.clinical_records(company_id,patient_id) values(company,patient) returning id into record;
  insert into lc_private.municipal_citizens(company_id,customer_id,patient_id)
  values(company,person,patient) returning id into citizen;
  insert into lc_private.municipal_oncology_screening_protocols
    (company_id,code,version_no,screening_kind,eligibility_reference,approval_reference,validity)
  values(company,'fixture',1,'cervical','ficticia','ficticia',daterange(current_date-5,current_date+5))
  returning id into protocol;
  insert into lc_private.municipal_oncology_screening_cases
    (company_id,protocol_id,citizen_id,patient_id,branch_id,staff_id,category_id,event_key,
     assessed_at,recorded_at,eligibility,assessment_notes)
  values(company,protocol,citizen,patient,unit,actor,category,gen_random_uuid(),t,t,'eligible','ficticia')
  returning id into screening_case;

  insert into lc_private.lab_tests(company_id,code,name) values(company,'fixture','Exame ficticio') returning id into lab_test;
  insert into lc_private.lab_analytes(company_id,test_id,name) values(company,lab_test,'Ficticio') returning id into analyte;
  insert into lc_private.lab_requests(company_id,branch_id,patient_id,record_id,customer_id,external_requester,requested_at)
  values(company,unit,patient,record,person,'Ficticio',t) returning id into lab_request;
  insert into lc_private.lab_request_items(company_id,branch_id,patient_id,request_id,test_id)
  values(company,unit,patient,lab_request,lab_test) returning id into lab_item;
  insert into lc_private.lab_request_items(company_id,branch_id,patient_id,request_id,test_id)
  values(company,unit,patient,lab_request,lab_test) returning id into other_item;
  insert into lc_private.lab_samples(company_id,branch_id,patient_id,request_id,staff_id,category_id,
    barcode,sample_type,collected_at)
  values(company,unit,patient,lab_request,actor,category,'fixture','ficticia',t+interval '4 min') returning id into sample;
  insert into lc_private.lab_sample_items(company_id,branch_id,patient_id,request_id,test_id,item_id,sample_id)
  values(company,unit,patient,lab_request,lab_test,lab_item,sample);
  insert into lc_private.lab_reports(company_id,branch_id,patient_id,request_id,test_id,item_id,version,staff_id,category_id,created_at)
  values(company,unit,patient,lab_request,lab_test,lab_item,1,actor,category,t+interval '5 min') returning id into report;
  insert into lc_private.lab_reports(company_id,branch_id,patient_id,request_id,test_id,item_id,version,staff_id,category_id,created_at)
  values(company,unit,patient,lab_request,lab_test,lab_item,2,actor,category,t+interval '7 min') returning id into newer_report;
  insert into lc_private.lab_results(company_id,branch_id,patient_id,request_id,test_id,item_id,report_id,sample_id,analyte_id,result_text)
  values(company,unit,patient,lab_request,lab_test,lab_item,report,sample,analyte,'Ficticio'),
    (company,unit,patient,lab_request,lab_test,lab_item,newer_report,sample,analyte,'Ficticio');

  insert into lc_private.imaging_modalities(company_id,code,name) values(company,'fixture','Ficticia') returning id into modality;
  insert into lc_private.imaging_exams(company_id,modality_id,code,name) values(company,modality,'fixture','Ficticio') returning id into exam;
  insert into lc_private.imaging_equipment(company_id,branch_id,modality_id,code,name)
  values(company,sister,modality,'fixture','Ficticio') returning id into equipment;
  insert into lc_private.imaging_requests(company_id,branch_id,patient_id,record_id,customer_id,external_requester,requested_at)
  values(company,sister,patient,record,person,'Ficticio',t) returning id into img_request;
  insert into lc_private.imaging_request_items(company_id,branch_id,patient_id,request_id,modality_id,exam_id)
  values(company,sister,patient,img_request,modality,exam) returning id into img_item;
  insert into lc_private.imaging_acquisitions(company_id,branch_id,patient_id,request_id,modality_id,exam_id,item_id,
    equipment_id,staff_id,category_id,performed_at)
  values(company,sister,patient,img_request,modality,exam,img_item,equipment,actor,category,t+interval '24 min')
  returning id into acquisition;
  insert into lc_private.imaging_reports(company_id,branch_id,patient_id,request_id,modality_id,exam_id,item_id,acquisition_id,
    version,staff_id,category_id,findings,conclusion,created_at)
  values(company,sister,patient,img_request,modality,exam,img_item,acquisition,1,actor,category,'Ficticio','Ficticia',t+interval '25 min')
  returning id into img_report;
  insert into lc_private.imaging_report_validations(company_id,branch_id,patient_id,request_id,modality_id,exam_id,item_id,
    acquisition_id,report_id,staff_id,category_id,validated_at)
  values(company,sister,patient,img_request,modality,exam,img_item,acquisition,img_report,actor,category,t+interval '26 min');
  insert into lc_private.clinical_encounters(company_id,branch_id,patient_id,customer_id,kind,status,started_at,ended_at)
  values(company,sister,patient,person,'individual','completed',t+interval '35 min',t+interval '36 min')
  returning id into encounter;
  insert into public.services(company_id,name) values(company,'Servico ficticio') returning id into service;
  insert into lc_private.municipal_regulation_centers(company_id,branch_id,code,name)
  values(company,unit,'fixture','Centro ficticio') returning id into center;
  insert into lc_private.municipal_regulation_requests(company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,
    requesting_category_id,service_id,modality,request_key,requested_at,clinical_justification)
  values(company,center,citizen,unit,actor,category,service,'oncology',gen_random_uuid(),t+interval '8 min','Ficticia')
  returning id into regulation;
  insert into lc_private.municipal_regulation_requests(company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,
    requesting_category_id,service_id,modality,request_key,requested_at,clinical_justification)
  values(company,center,citizen,sister,actor,category,service,'oncology',gen_random_uuid(),t+interval '8 min','Ficticia')
  returning id into other_regulation;
  insert into lc_private.municipal_oncology_cases(company_id,citizen_id,patient_id,branch_id,staff_id,category_id,
    regulation_id,event_key,opened_at,reason)
  values(company,citizen,patient,sister,actor,category,regulation,gen_random_uuid(),t+interval '9 min','Ficticio')
  returning id into oncology_case;

  return jsonb_build_object('company_id',company,'branch_id',unit,'sister',sister,'staff_id',actor,
    'category_id',category,'patient_id',patient,'citizen_id',citizen,'protocol_id',protocol,'case_id',screening_case,
    'lab_request_id',lab_request,'lab_item_id',lab_item,'other_item',other_item,'test_id',lab_test,
    'lab_sample_id',sample,'lab_report_id',report,'newer_report',newer_report,'imaging_item_id',img_item,
    'imaging_acquisition_id',acquisition,'imaging_report_id',img_report,'encounter_id',encounter,
    'regulation_id',regulation,'other_regulation',other_regulation,'oncology_case_id',oncology_case,'t',t);
end
$$;

create function pg_temp.screening_event(f jsonb, kind text, minutes integer, extra jsonb default '{}')
returns uuid language plpgsql as $$
declare result uuid;
begin
  insert into lc_private.municipal_oncology_screening_events (
    company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
    cycle_id,review_id,revised_eligibility,lab_request_id,lab_item_id,lab_sample_id,lab_report_id,
    imaging_item_id,imaging_acquisition_id,imaging_report_id,encounter_id,external_exam_ref,external_report_ref,
    result_class,regulation_id,oncology_case_id)
  select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),kind,
    (f->>'t')::timestamptz+make_interval(mins=>minutes),'Ficticio',
    cycle_id,review_id,revised_eligibility,lab_request_id,lab_item_id,lab_sample_id,lab_report_id,
    imaging_item_id,imaging_acquisition_id,imaging_report_id,encounter_id,external_exam_ref,external_report_ref,
    result_class,regulation_id,oncology_case_id
  from jsonb_populate_record(null::lc_private.municipal_oncology_screening_events,
    jsonb_build_object('company_id',f->'company_id','case_id',f->'case_id','branch_id',f->'branch_id',
      'patient_id',f->'patient_id','staff_id',f->'staff_id','category_id',f->'category_id') || extra)
  returning id into result;
  return result;
end
$$;

insert into lc_private.municipalities(ibge_code,name,uf) values('0000000','Municipio ficticio','SP');
create temp table screening_fixtures(label text primary key, fixture jsonb not null);
insert into screening_fixtures values
  ('A',pg_temp.screening_fixture('Empresa ficticia A')),
  ('B',pg_temp.screening_fixture('Empresa ficticia B'));
