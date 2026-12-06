-- Load the 088 fixture preamble and the 085 assessment helpers in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.staging_demand(f jsonb,exam_event uuid,quantity integer default 1)
returns uuid language sql as $$
 insert into lc_private.municipal_regulation_demand_items(company_id,request_id,item_key,demand_kind,
  imaging_modality_id,imaging_exam_id,quantity,clinical_detail,recorded_at,oncology_staging_exam_event_id)
 select i.company_id,(f->>'designated_request')::uuid,gen_random_uuid(),'imaging',
  i.modality_id,i.exam_id,quantity,'Fictícia',clock_timestamp(),exam_event
 from lc_private.imaging_request_items i where i.id=(f->>'imaging_item_id')::uuid
 returning id
$$;

create function pg_temp.reject_staging_demand(f jsonb,exam_event uuid,quantity integer)
returns void language plpgsql as $$
begin
 perform pg_temp.staging_demand(f,exam_event,quantity);
 raise exception 'unexpected staging demand';
exception when check_violation then
 if position('matching exam, confirmed diagnosis and scoped referral' in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 exam uuid;
 confirmation uuid;
 demand uuid;
 queue_id uuid;
 diagnosis uuid;
 stage uuid;
 diagnosis_source uuid;
begin
 select related_event_id into exam from lc_private.municipal_oncology_case_events where id=(a->>'report')::uuid;
 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 perform pg_temp.reject_staging_demand(a,exam,1);

 confirmation:=pg_temp.queue_event(a,'diagnosis_confirmed',clock_timestamp(),jsonb_build_object(
  'clinical_entry_id',a->'clinical_condition','related_event_id',a->'report'));
 perform pg_temp.reject_staging_demand(a,(a->>'report')::uuid,1);
 perform pg_temp.reject_staging_demand(a,exam,2);
 perform pg_temp.reject_staging_demand(b,exam,1);
 demand:=pg_temp.staging_demand(a,exam);
 begin
  perform pg_temp.staging_demand(a,exam);
  raise exception 'duplicate staging demand accepted';
 exception when unique_violation then
  if position('oncology_staging_demand_event_idx' in sqlerrm)=0 then raise; end if;
 end;
 perform pg_temp.reject_oncology_queue(a,demand,(b->>'suspicion')::uuid,'scoped clinical milestone');
 perform pg_temp.reject_oncology_queue(a,demand,(a->>'suspicion')::uuid,'milestone is obsolete');
 queue_id:=pg_temp.enroll_oncology(a,demand,confirmation);
 if not exists(select from lc_private.municipal_oncology_staging_queue v where v.entry_id=queue_id
  and v.staging_status='awaiting_diagnostic_classification' and v.current_report_event_id=(a->>'report')::uuid)
 then raise exception 'staging queue did not show validated report and pending classification'; end if;

 insert into lc_private.health_diagnosis_codes values('fixture-092','FICTICIO','Fictícia');
 a:=a||jsonb_build_object('t',clock_timestamp());
 diagnosis_source:=pg_temp.assessment_entry(a,'condition',0);
 diagnosis:=pg_temp.assessment_event(a,'diagnostic_classification_recorded',0,jsonb_build_object(
  'clinical_entry_id',diagnosis_source,'assessment_anchor_id',confirmation,
  'diagnosis_version','fixture-092','diagnosis_code','FICTICIO'));
 if not exists(select from lc_private.municipal_oncology_staging_queue v where v.entry_id=queue_id
  and v.current_diagnostic_classification_id=diagnosis and v.staging_status='awaiting_stage')
 then raise exception 'staging queue did not reflect diagnostic classification'; end if;

 stage:=pg_temp.assessment_event(a,'clinical_stage_recorded',0,jsonb_build_object(
  'clinical_entry_id',pg_temp.assessment_entry(a,'progress',0),'assessment_anchor_id',diagnosis,
  'staging_system','TNM','staging_edition','Fictícia','stage_group','Fictício'));
 if not exists(select from lc_private.municipal_oncology_staging_queue v where v.entry_id=queue_id
  and v.current_stage_id=stage and v.staging_status='stage_documented')
 then raise exception 'staging queue did not reflect recorded stage'; end if;

 perform pg_temp.assessment_entry(a,'condition',0,diagnosis_source);
 if not exists(select from lc_private.municipal_oncology_staging_queue v where v.entry_id=queue_id
  and v.current_stage_id is null and v.staging_status='awaiting_diagnostic_classification')
  or not exists(select from lc_private.municipal_oncology_case_events where id=stage)
 then raise exception 'staging queue did not preserve history after clinical correction'; end if;
end
$$;
set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_staging_queue;
 raise exception 'authenticated unexpectedly read staging queue';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_staging_queue) then raise exception 'fixtures survived rollback'; end if;
end
$$;
