\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.assessment_event(f jsonb,k text,minutes int,extra jsonb default '{}')
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.municipal_oncology_case_events
  (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
   clinical_entry_id,suspicion_origin,related_event_id,imaging_item_id,imaging_validated_report_id,
   assessment_anchor_id,previous_assessment_id,diagnosis_version,diagnosis_code,staging_system,staging_edition,
   stage_group,tnm_t,tnm_n,tnm_m)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),k,
  (f->>'t')::timestamptz+make_interval(mins=>minutes),'Fictício',
  clinical_entry_id,suspicion_origin,related_event_id,imaging_item_id,imaging_validated_report_id,
  assessment_anchor_id,previous_assessment_id,diagnosis_version,diagnosis_code,staging_system,staging_edition,
  stage_group,tnm_t,tnm_n,tnm_m
 from jsonb_populate_record(null::lc_private.municipal_oncology_case_events,
  jsonb_build_object('company_id',f->'company_id','case_id',f->'oncology_case_id','branch_id',f->'sister',
   'patient_id',f->'patient_id','staff_id',f->'staff_id','category_id',f->'category_id')||extra)
 returning id into result;
 return result;
end
$$;

create function pg_temp.assessment_entry(f jsonb,k text,minutes int,prev uuid default null)
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,
  category_id,entry_type,clinical_at,body,previous_entry_id,correction_reason)
 select p.company_id,(f->>'sister')::uuid,p.id,r.id,(f->>'staff_id')::uuid,(f->>'category_id')::uuid,k,
  (f->>'t')::timestamptz+make_interval(mins=>minutes),'Fictício',prev,
  case when prev is not null then 'Fictícia' end
 from lc_private.clinical_patients p join lc_private.clinical_records r on (r.company_id,r.patient_id)=(p.company_id,p.id)
 where p.id=(f->>'patient_id')::uuid returning id into result;
 return result;
end
$$;

create function pg_temp.reject_assessment(f jsonb,k text,m int,p jsonb,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.assessment_event(f,k,m,p);
 raise exception 'unexpected acceptance: %',k;
exception when check_violation or unique_violation or foreign_key_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=(select fixture from screening_fixtures where label='A');
 b jsonb:=(select fixture from screening_fixtures where label='B');
 suspicion uuid; exam uuid; report uuid; confirmation uuid;
 progress uuid; condition_entry uuid; stage_source uuid; condition_revision uuid; stage_revision uuid;
 other_note uuid; first_diagnosis uuid; current_diagnosis uuid; first_stage uuid; revised_stage uuid; stage_after_revision uuid;
 diagnostic_payload jsonb; stage_payload jsonb;
begin
 insert into lc_private.health_diagnosis_codes values
 ('fixture-085','FICTICIO-A','Classificação fictícia A'),('fixture-085','FICTICIO-B','Classificação fictícia B');
 progress:=pg_temp.assessment_entry(a,'progress',19);
 condition_entry:=pg_temp.assessment_entry(a,'condition',26);
 stage_source:=pg_temp.assessment_entry(a,'progress',29);
 other_note:=pg_temp.assessment_entry(b,'condition',19);
 suspicion:=pg_temp.assessment_event(a,'suspicion_recorded',20,jsonb_build_object(
  'clinical_entry_id',progress,'suspicion_origin','clinical'));
 perform pg_temp.assessment_event(b,'suspicion_recorded',20,jsonb_build_object(
  'clinical_entry_id',other_note,'suspicion_origin','clinical'));
 diagnostic_payload:=jsonb_build_object('clinical_entry_id',condition_entry,'assessment_anchor_id',suspicion,
  'diagnosis_version','fixture-085','diagnosis_code','FICTICIO-A');
 perform pg_temp.reject_assessment(a,'diagnostic_classification_recorded',26,diagnostic_payload,
  'requires explicit confirmation');
 exam:=pg_temp.assessment_event(a,'diagnostic_exam_requested',23,jsonb_build_object('imaging_item_id',a->'imaging_item_id'));
 report:=pg_temp.assessment_event(a,'diagnostic_report_recorded',26,jsonb_build_object(
  'related_event_id',exam,'imaging_validated_report_id',a->'imaging_report_id'));
 confirmation:=pg_temp.assessment_event(a,'diagnosis_confirmed',27,jsonb_build_object(
  'clinical_entry_id',condition_entry,'related_event_id',report));

 diagnostic_payload:=diagnostic_payload||jsonb_build_object('assessment_anchor_id',confirmation);
 perform pg_temp.reject_assessment(a,'diagnostic_classification_recorded',28,
  diagnostic_payload||'{"diagnosis_code":"MISSING"}','oncology_assessment_diagnosis_fk');
 perform pg_temp.reject_assessment(a,'diagnostic_classification_recorded',28,
  diagnostic_payload||'{"tnm_t":"FICTICIO","tnm_n":"FICTICIO","tnm_m":"FICTICIO"}','oncology_assessment_fields_check');
 perform pg_temp.reject_assessment(b,'diagnostic_classification_recorded',28,
  diagnostic_payload||jsonb_build_object('clinical_entry_id',other_note),'outside this case and unit');
 perform pg_temp.reject_assessment(a,'diagnostic_classification_recorded',28,
  diagnostic_payload||jsonb_build_object('branch_id',a->'branch_id'),'invalid oncology chronology');

 first_diagnosis:=pg_temp.assessment_event(a,'diagnostic_classification_recorded',28,diagnostic_payload);
 perform pg_temp.reject_assessment(a,'diagnostic_classification_recorded',28,diagnostic_payload,'oncology_assessment_root_idx');
 stage_payload:=jsonb_build_object('clinical_entry_id',stage_source,'assessment_anchor_id',first_diagnosis,
  'staging_system','TNM','staging_edition','fictícia','stage_group','FICTICIO',
  'tnm_t','FICTICIO','tnm_n','FICTICIO','tnm_m','FICTICIO');
 perform pg_temp.reject_assessment(a,'clinical_stage_recorded',29,
  stage_payload||jsonb_build_object('assessment_anchor_id',confirmation),'requires a current diagnostic classification');
 perform pg_temp.reject_assessment(a,'clinical_stage_recorded',29,
  stage_payload||'{"tnm_m":null}','oncology_assessment_fields_check');
 first_stage:=pg_temp.assessment_event(a,'clinical_stage_recorded',29,stage_payload);
 perform pg_temp.reject_assessment(a,'clinical_stage_recorded',29,
  stage_payload||jsonb_build_object('previous_assessment_id',first_stage),'must follow the clinical record correction');

 stage_revision:=pg_temp.assessment_entry(a,'progress',29,stage_source);
 perform pg_temp.reject_assessment(a,'clinical_stage_recorded',30,stage_payload,'superseded oncology clinical evidence');
 stage_payload:=stage_payload||jsonb_build_object('clinical_entry_id',stage_revision,'stage_group','REVISAO FICTICIA');
 revised_stage:=pg_temp.assessment_event(a,'clinical_stage_recorded',30,stage_payload||jsonb_build_object('previous_assessment_id',first_stage));
 if exists(select from lc_private.municipal_oncology_current_assessments where id=first_stage)
  or not exists(select from lc_private.municipal_oncology_current_assessments where id=revised_stage) then
  raise exception 'incorrect current staging version';
 end if;

 condition_revision:=pg_temp.assessment_entry(a,'condition',26,condition_entry);
 perform pg_temp.reject_assessment(a,'clinical_stage_recorded',31,stage_payload,'requires a current diagnostic classification');
 current_diagnosis:=pg_temp.assessment_event(a,'diagnostic_classification_recorded',31,
  diagnostic_payload||jsonb_build_object('clinical_entry_id',condition_revision,'diagnosis_code','FICTICIO-B',
  'previous_assessment_id',first_diagnosis));
 if exists(select from lc_private.municipal_oncology_current_assessments where id in (first_diagnosis,first_stage,revised_stage))
  or not exists(select from lc_private.municipal_oncology_current_assessments where id=current_diagnosis) then
  raise exception 'revised diagnosis must invalidate the prior staging projection';
 end if;
 stage_after_revision:=pg_temp.assessment_event(a,'clinical_stage_recorded',32,
  stage_payload||jsonb_build_object('assessment_anchor_id',current_diagnosis));
 if not exists(select from lc_private.municipal_oncology_current_assessments where id=stage_after_revision)
  or not exists(select from lc_private.municipal_oncology_case_events where id=first_stage) then
  raise exception 'current assessment or original history missing';
 end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_current_assessments;
 raise exception 'authenticated unexpectedly read staging';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
begin
 if exists(select from public.companies where name in ('Empresa ficticia A','Empresa ficticia B'))
 or exists(select from lc_private.health_diagnosis_codes where version='fixture-085') then
  raise exception 'fixtures survived rollback';
 end if;
end
$$;
