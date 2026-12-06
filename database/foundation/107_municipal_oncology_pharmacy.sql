-- 107: link issued prescriptions and read canonical pharmacy dispensations in oncology.
alter table lc_private.municipal_oncology_case_events
 add column oncology_prescription_id uuid,
 add column oncology_prescription_diagnosis_id uuid,
 drop constraint municipal_oncology_case_event_kind_check,
 drop constraint municipal_oncology_investigation_fields_check,
 add constraint municipal_oncology_case_event_kind_check check(event_kind in (
  'registration_review','navigation_contact','care_coordination','closure',
  'suspicion_recorded','diagnostic_evidence_added','diagnostic_exam_requested','diagnostic_report_recorded',
  'biopsy_requested','biopsy_execution_recorded','diagnostic_pending_opened','diagnostic_pending_resolved',
  'diagnostic_referral','diagnosis_confirmed','deadline_opened','deadline_completed','diagnostic_classification_recorded','clinical_stage_recorded',
  'navigation_assignment','navigation_release','navigation_task_opened','navigation_task_resolved','navigation_task_cancelled','treatment_started',
  'chemotherapy_order_linked','chemotherapy_session_recorded',
  'radiotherapy_order_linked','radiotherapy_fraction_recorded',
  'surgery_order_linked','surgery_execution_recorded',
  'systemic_order_linked','systemic_execution_recorded','systemic_followup_recorded','oncology_prescription_linked')),
 add constraint municipal_oncology_investigation_fields_check check (
  (event_kind='suspicion_recorded')=(suspicion_origin is not null)
  and (suspicion_origin is null or suspicion_origin in ('clinical','screening'))
  and (screening_referral_id is not null)=coalesce(suspicion_origin='screening',false)
  and (event_kind in ('suspicion_recorded','diagnostic_evidence_added','diagnosis_confirmed',
     'diagnostic_classification_recorded','clinical_stage_recorded','treatment_started','chemotherapy_session_recorded','radiotherapy_fraction_recorded','surgery_execution_recorded','systemic_execution_recorded','systemic_followup_recorded'))=(clinical_entry_id is not null)
  and num_nonnulls(lab_item_id,imaging_item_id)=case when event_kind='diagnostic_exam_requested' then 1 else 0 end
  and num_nonnulls(lab_validated_report_id,imaging_validated_report_id)=case when event_kind='diagnostic_report_recorded' then 1 else 0 end
  and (care_order_id is not null)=(event_kind in ('biopsy_requested','chemotherapy_order_linked','radiotherapy_order_linked','surgery_order_linked','systemic_order_linked'))
  and (care_execution_id is not null)=(event_kind in ('biopsy_execution_recorded','treatment_started'))
  and (regulation_id is not null)=(event_kind='diagnostic_referral')
  and (event_kind not in ('diagnostic_report_recorded','biopsy_execution_recorded','diagnostic_pending_resolved',
                         'diagnosis_confirmed','chemotherapy_session_recorded','radiotherapy_fraction_recorded','surgery_execution_recorded','systemic_execution_recorded','systemic_followup_recorded') or related_event_id is not null)
  and (related_event_id is null or event_kind in ('diagnostic_report_recorded','biopsy_execution_recorded',
     'diagnostic_pending_opened','diagnostic_pending_resolved','diagnosis_confirmed','chemotherapy_session_recorded','radiotherapy_fraction_recorded','surgery_execution_recorded','systemic_execution_recorded','systemic_followup_recorded','oncology_prescription_linked'))
 ),

 add constraint oncology_prescription_scope_fk foreign key(company_id,branch_id,patient_id,oncology_prescription_id)
  references lc_private.pharmacy_prescriptions(company_id,branch_id,patient_id,id),
 add constraint oncology_prescription_diagnosis_fk foreign key(company_id,oncology_prescription_diagnosis_id)
  references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_prescription_fields_check check (
  num_nonnulls(oncology_prescription_id,oncology_prescription_diagnosis_id)
   = case when event_kind='oncology_prescription_linked' then 2 else 0 end
 );
create unique index oncology_case_prescription_idx
 on lc_private.municipal_oncology_case_events(oncology_prescription_id) where oncology_prescription_id is not null;
create index oncology_case_prescription_scope_idx
 on lc_private.municipal_oncology_case_events(company_id,branch_id,patient_id,oncology_prescription_id)
 where oncology_prescription_id is not null;
create index oncology_case_prescription_diagnosis_idx
 on lc_private.municipal_oncology_case_events(company_id,oncology_prescription_diagnosis_id)
 where oncology_prescription_diagnosis_id is not null;

create function lc_private.guard_oncology_prescription_link()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.event_kind<>'oncology_prescription_linked' then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology prescription linkage requires read committed' using errcode='25001';
 end if;
 if not exists (
  select from lc_private.pharmacy_prescriptions p
  join lc_private.municipal_oncology_current_assessments d on (d.company_id,d.branch_id,d.patient_id)=
   (p.company_id,p.branch_id,p.patient_id)
  where (p.company_id,p.branch_id,p.patient_id,p.id,d.case_id,d.id)=
    (new.company_id,new.branch_id,new.patient_id,new.oncology_prescription_id,new.case_id,new.oncology_prescription_diagnosis_id)
   and p.status='issued' and d.event_kind='diagnostic_classification_recorded'
   and p.issued_at between d.event_at and new.event_at
   and (new.related_event_id is null or exists (
    select from lc_private.municipal_oncology_case_events e
    join lc_private.care_orders o on (o.company_id,o.branch_id,o.patient_id,o.id)=
     (e.company_id,e.branch_id,e.patient_id,e.care_order_id)
    where (e.company_id,e.case_id,e.branch_id,e.patient_id,e.id)=
     (new.company_id,new.case_id,new.branch_id,new.patient_id,new.related_event_id)
     and e.event_kind in ('chemotherapy_order_linked','radiotherapy_order_linked','surgery_order_linked','systemic_order_linked')
     and o.context_id=p.context_id and o.ordered_at<=p.issued_at
     and coalesce(e.chemotherapy_diagnosis_id,e.radiotherapy_diagnosis_id,e.surgery_diagnosis_id,e.systemic_diagnosis_id)=d.id
   ))
  for share of p
 ) then raise exception 'oncology prescription requires an issued, same-unit prescription and matching diagnosis and order evidence'
  using errcode='23514'; end if;
 return new;
end
$$;
create trigger zzzzzzz_oncology_prescription_link_guard before insert on lc_private.municipal_oncology_case_events
 for each row execute function lc_private.guard_oncology_prescription_link();
revoke all on function lc_private.guard_oncology_prescription_link() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_pharmacy_status
with (security_invoker=true,security_barrier=true) as
select e.company_id,e.branch_id,e.case_id,e.id as prescription_link_event_id,
 p.id as prescription_id,p.issued_at,p.valid_until,p.status as prescription_status,
 e.related_event_id as therapy_order_event_id,
 i.id as prescription_item_id,i.medication_id,i.quantity as prescribed_quantity,
 totals.dispensed_quantity,totals.last_dispensed_at,
 case when diagnosis.id is null or p.issued_at>e.event_at or p.issued_at<diagnosis.event_at
      or (e.related_event_id is not null and (linked_order.id is null
       or linked_order.context_id is distinct from p.context_id or linked_order.ordered_at>p.issued_at))
      or totals.dispensed_quantity>i.quantity then 'evidence_review_required'
      when p.status='cancelled' then 'prescription_cancelled'
      when p.status<>'issued' then 'prescription_not_issued'
      when i.id is null then 'no_items_recorded'
      when totals.dispensed_quantity=i.quantity then 'fully_dispensed'
      when p.valid_until<statement_timestamp() then 'prescription_expired'
      when totals.dispensed_quantity>0 then 'partially_dispensed'
      else 'awaiting_dispensation' end as documentation_status
from lc_private.municipal_oncology_case_events e
join lc_private.pharmacy_prescriptions p on (p.company_id,p.branch_id,p.patient_id,p.id)=
 (e.company_id,e.branch_id,e.patient_id,e.oncology_prescription_id)
left join lc_private.municipal_oncology_current_assessments diagnosis
 on (diagnosis.company_id,diagnosis.id)=(e.company_id,e.oncology_prescription_diagnosis_id)
left join lc_private.municipal_oncology_case_events order_event on (order_event.company_id,order_event.id)=
 (e.company_id,e.related_event_id)
left join lc_private.care_orders linked_order on (linked_order.company_id,linked_order.branch_id,linked_order.patient_id,linked_order.id)=
 (e.company_id,e.branch_id,e.patient_id,order_event.care_order_id)
left join lc_private.pharmacy_prescription_items i on (i.company_id,i.branch_id,i.patient_id,i.prescription_id)=
 (p.company_id,p.branch_id,p.patient_id,p.id)
cross join lateral (
 select coalesce(sum(di.quantity),0) as dispensed_quantity,max(d.dispensed_at) as last_dispensed_at
 from lc_private.pharmacy_dispensation_items di
 join lc_private.pharmacy_dispensations d on (d.company_id,d.branch_id,d.patient_id,d.prescription_id,d.id)=
  (di.company_id,di.branch_id,di.patient_id,di.prescription_id,di.dispensation_id)
 where (di.company_id,di.branch_id,di.patient_id,di.prescription_id,di.medication_id,di.prescription_item_id)=
  (i.company_id,i.branch_id,i.patient_id,i.prescription_id,i.medication_id,i.id)
) totals
where e.event_kind='oncology_prescription_linked';
revoke all on lc_private.municipal_oncology_pharmacy_status from public,anon,authenticated,service_role;
