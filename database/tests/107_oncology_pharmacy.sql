-- Load the 088 fixture and the 085, 096 and 106 helpers in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.oncology_prescription(f jsonb,prescription uuid,diagnosis uuid,order_event uuid default null)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,oncology_prescription_id,oncology_prescription_diagnosis_id,related_event_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'oncology_prescription_linked',
  clock_timestamp(),'Fictícia',prescription,diagnosis,order_event) returning id
$$;

create function pg_temp.reject_oncology_prescription(f jsonb,prescription uuid,diagnosis uuid,order_event uuid default null)
returns void language plpgsql as $$
begin
 perform pg_temp.oncology_prescription(f,prescription,diagnosis,order_event);
 raise exception 'unexpected prescription link';
exception when check_violation then
 if position('same-unit prescription and matching diagnosis and order evidence' in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture((select fixture from screening_fixtures where label='A'));
 b jsonb:=pg_temp.queue_clinical_fixture((select fixture from screening_fixtures where label='B'));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 patient uuid:=(a->>'patient_id')::uuid;
 actor uuid:=(a->>'staff_id')::uuid;
 category uuid:=(a->>'category_id')::uuid;
 diagnosis uuid;
 visit uuid;
 context_id uuid;
 plan_id uuid;
 proc uuid;
 ord uuid;
 order_event uuid;
 prescription uuid;
 no_context_prescription uuid;
 outsider_prescription uuid;
 pharmacy_item uuid;
 medication uuid;
 lot uuid;
 dispensation uuid;
 link_event uuid;
begin
 insert into lc_private.health_diagnosis_codes values('fixture-096','FICTICIO','Fictícia');
 a:=pg_temp.treatment_diagnosis(a);
 b:=pg_temp.treatment_diagnosis(b);
 diagnosis:=(a->>'diagnosis')::uuid;
 insert into lc_private.clinical_encounters(company_id,branch_id,patient_id,customer_id,kind,status,started_at)
 select co,unit_id,patient,customer_id,'individual','in_progress',clock_timestamp()
 from lc_private.clinical_patients where id=patient returning id into visit;
 insert into lc_private.clinical_encounter_staff(company_id,branch_id,patient_id,encounter_id,staff_id,category_id)
 values(co,unit_id,patient,visit,actor,category);
 insert into lc_private.care_contexts(company_id,branch_id,patient_id,encounter_id)
 values(co,unit_id,patient,visit) returning id into context_id;
 insert into lc_private.clinical_therapy_plans(company_id,branch_id,patient_id,encounter_id,staff_id,category_id,goals,status,created_at)
 values(co,unit_id,patient,visit,actor,category,'Fictício','active',clock_timestamp()) returning id into plan_id;
 insert into lc_private.care_procedure_catalog(company_id,code,name,is_oncology_therapeutic,oncology_systemic_therapy_kind)
 values(co,'fixture-107','Fictício',true,'hormone_therapy') returning id into proc;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(co,unit_id,patient,context_id,actor,category,proc,'Fictícia',clock_timestamp()) returning id into ord;
 order_event:=pg_temp.systemic_order(a,ord,plan_id,diagnosis,'hormone_therapy');

 insert into lc_private.pharmacy_prescriptions(company_id,branch_id,patient_id,context_id,staff_id,category_id,issued_at,status)
 values(co,unit_id,patient,context_id,actor,category,clock_timestamp(),'draft') returning id into prescription;
 insert into lc_private.pharmacy_prescriptions(company_id,branch_id,patient_id,staff_id,category_id,issued_at,status)
 values(co,unit_id,patient,actor,category,clock_timestamp(),'issued') returning id into no_context_prescription;
 insert into lc_private.pharmacy_prescriptions(company_id,branch_id,patient_id,staff_id,category_id,issued_at,status)
 values((b->>'company_id')::uuid,(b->>'sister')::uuid,(b->>'patient_id')::uuid,(b->>'staff_id')::uuid,
  (b->>'category_id')::uuid,clock_timestamp(),'issued') returning id into outsider_prescription;
 perform pg_temp.reject_oncology_prescription(a,prescription,diagnosis,order_event);
 update lc_private.pharmacy_prescriptions set status='issued' where id=prescription;
 perform pg_temp.reject_oncology_prescription(a,outsider_prescription,diagnosis);
 perform pg_temp.reject_oncology_prescription(a,prescription,(b->>'diagnosis')::uuid,order_event);
 perform pg_temp.reject_oncology_prescription(a,no_context_prescription,diagnosis,order_event);

 link_event:=pg_temp.oncology_prescription(a,prescription,diagnosis,order_event);
 perform pg_temp.oncology_prescription(a,no_context_prescription,diagnosis);
 if not exists(select from lc_private.municipal_oncology_pharmacy_status
  where prescription_link_event_id=link_event and documentation_status='no_items_recorded')
 then raise exception 'empty prescription not shown'; end if;

 insert into lc_private.pharmacy_medications(company_id,code,name,strength,dosage_form,stock_unit)
 values(co,'fixture-107','Fictício','Fictícia','Fictícia','unidade') returning id into medication;
 insert into lc_private.pharmacy_lots(company_id,medication_id,lot_number,expires_on)
 values(co,medication,'FICTICIO',current_date+10) returning id into lot;
 insert into lc_private.pharmacy_stock(company_id,branch_id,medication_id,lot_id,quantity)
 values(co,unit_id,medication,lot,10);
 insert into lc_private.pharmacy_prescription_items(company_id,branch_id,patient_id,prescription_id,medication_id,quantity,instructions)
 values(co,unit_id,patient,prescription,medication,4,'Fictícias') returning id into pharmacy_item;
 insert into lc_private.pharmacy_dispensations(company_id,branch_id,patient_id,prescription_id,staff_id,category_id,dispensed_at)
 values(co,unit_id,patient,prescription,actor,category,clock_timestamp()) returning id into dispensation;
 insert into lc_private.pharmacy_dispensation_items(company_id,branch_id,patient_id,prescription_id,dispensation_id,prescription_item_id,medication_id,lot_id,quantity)
 values(co,unit_id,patient,prescription,dispensation,pharmacy_item,medication,lot,1);
 if not exists(select from lc_private.municipal_oncology_pharmacy_status where prescription_item_id=pharmacy_item
  and dispensed_quantity=1 and documentation_status='partially_dispensed')
 then raise exception 'partial dispensation missing'; end if;
 insert into lc_private.pharmacy_dispensations(company_id,branch_id,patient_id,prescription_id,staff_id,category_id,dispensed_at)
 values(co,unit_id,patient,prescription,actor,category,clock_timestamp()) returning id into dispensation;
 insert into lc_private.pharmacy_dispensation_items(company_id,branch_id,patient_id,prescription_id,dispensation_id,prescription_item_id,medication_id,lot_id,quantity)
 values(co,unit_id,patient,prescription,dispensation,pharmacy_item,medication,lot,3);
 if not exists(select from lc_private.municipal_oncology_pharmacy_status where prescription_item_id=pharmacy_item
  and dispensed_quantity=4 and documentation_status='fully_dispensed')
  or not exists(select from lc_private.pharmacy_stock where lot_id=lot and quantity=10)
  or exists(select from lc_private.municipal_oncology_case_events where event_kind='treatment_started')
 then raise exception 'dispensation projection, stock or treatment start incorrect'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_pharmacy_status;
 raise exception 'authenticated unexpectedly read oncology pharmacy';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_pharmacy_status) then raise exception 'fixtures survived rollback'; end if;
end
$$;
