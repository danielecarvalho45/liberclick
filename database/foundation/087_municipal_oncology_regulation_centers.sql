-- 087: designate an existing municipal regulation center, with immutable approval history.
create table lc_private.municipal_oncology_center_designations (
 company_id uuid not null,
 id uuid not null default gen_random_uuid(),
 center_id uuid not null,
 branch_id uuid not null,
 designated_by_staff_id uuid not null,
 validity tstzrange not null check (
  not isempty(validity) and not lower_inf(validity) and not upper_inf(validity)
  and isfinite(lower(validity)) and isfinite(upper(validity))
  and lower_inc(validity) and not upper_inc(validity)
 ),
 approval_ref text not null check(length(btrim(approval_ref))>0),
 recorded_at timestamptz not null default now(),
 revoked_at timestamptz,
 revoked_by_staff_id uuid,
 revocation_ref text,
 effective_validity tstzrange generated always as (
  case when revoked_at is null then validity
       when revoked_at<=lower(validity) then 'empty'::tstzrange
       else tstzrange(lower(validity),least(upper(validity),revoked_at),'[)') end
 ) stored,
 primary key(company_id,id),
 unique(company_id,id,center_id,branch_id),
 foreign key(company_id,center_id,branch_id)
  references lc_private.municipal_regulation_centers(company_id,id,branch_id),
 foreign key(company_id,branch_id,designated_by_staff_id)
  references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,branch_id,revoked_by_staff_id)
  references public.staff_branches(company_id,branch_id,staff_id),
 check (
  num_nonnulls(revoked_at,revoked_by_staff_id,revocation_ref)=0 or
  (num_nonnulls(revoked_at,revoked_by_staff_id,revocation_ref)=3
   and revoked_at>=recorded_at and length(btrim(revocation_ref))>0)
 ),
 exclude using gist(company_id with =,center_id with =,effective_validity with &&)
);
create index oncology_center_designation_center_idx
 on lc_private.municipal_oncology_center_designations(company_id,center_id,branch_id);
create index oncology_center_designation_actor_idx
 on lc_private.municipal_oncology_center_designations(company_id,branch_id,designated_by_staff_id);
create index oncology_center_designation_revoker_idx
 on lc_private.municipal_oncology_center_designations(company_id,branch_id,revoked_by_staff_id)
 where revoked_by_staff_id is not null;
alter table lc_private.municipal_oncology_center_designations enable row level security;
revoke all on lc_private.municipal_oncology_center_designations from public,anon,authenticated,service_role;

create function lc_private.guard_oncology_center_designation()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='INSERT' then
  if num_nonnulls(new.revoked_at,new.revoked_by_staff_id,new.revocation_ref)<>0
    or upper(new.validity)<=clock_timestamp()
    or not lc_private.clinical_documentation_actor_active(new.company_id,new.branch_id,new.designated_by_staff_id)
    or not exists (
      select from lc_private.municipal_regulation_centers c
      join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(c.company_id,c.branch_id)
      where (c.company_id,c.id,c.branch_id)=(new.company_id,new.center_id,new.branch_id)
       and c.active and u.active
    ) then raise exception 'active unit, center, and designator required' using errcode='23514'; end if;
  new.recorded_at:=clock_timestamp();
  return new;
 end if;
 if tg_op='UPDATE' then
  if old.revoked_at is null and new.revoked_by_staff_id is not null and new.revocation_ref is not null
     and (to_jsonb(new)-array['revoked_at','revoked_by_staff_id','revocation_ref','effective_validity'])
      = (to_jsonb(old)-array['revoked_at','revoked_by_staff_id','revocation_ref','effective_validity'])
     and lc_private.clinical_documentation_actor_active(old.company_id,old.branch_id,new.revoked_by_staff_id) then
   new.revoked_at:=clock_timestamp();
   return new;
  end if;
 end if;
 raise exception 'designation history is immutable except for recorded revocation' using errcode='23514';
end
$$;
create trigger oncology_center_designation_guard before insert or update or delete
 on lc_private.municipal_oncology_center_designations for each row execute function lc_private.guard_oncology_center_designation();

alter table lc_private.municipal_regulation_requests
 add column oncology_designation_id uuid,
 add constraint oncology_request_designation_fk
  foreign key(company_id,oncology_designation_id,center_id,requesting_branch_id)
  references lc_private.municipal_oncology_center_designations(company_id,id,center_id,branch_id),
 add constraint oncology_request_modality_check check(oncology_designation_id is null or modality='oncology');
create index oncology_request_designation_idx
 on lc_private.municipal_regulation_requests(company_id,oncology_designation_id,center_id,requesting_branch_id)
 where oncology_designation_id is not null;

create function lc_private.guard_oncology_center_request()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='DELETE' then
  if old.oncology_designation_id is null then return old; end if;
  raise exception 'designated oncology request history is immutable' using errcode='23514';
 elsif tg_op='UPDATE' then
  if old.oncology_designation_id is null and new.oncology_designation_id is null then return new; end if;
  raise exception 'designated oncology request history is immutable' using errcode='23514';
 end if;
 if new.oncology_designation_id is null then return new; end if;

 perform 1 from lc_private.municipal_oncology_center_designations d
 join lc_private.municipal_regulation_centers c on (c.company_id,c.id,c.branch_id)=(d.company_id,d.center_id,d.branch_id)
 join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(d.company_id,d.branch_id)
 where (d.company_id,d.id,d.center_id,d.branch_id)=
       (new.company_id,new.oncology_designation_id,new.center_id,new.requesting_branch_id)
  and c.active and u.active and d.revoked_at is null
  and d.effective_validity @> new.requested_at and new.requested_at>=d.recorded_at
  and new.requested_at<=clock_timestamp() and d.effective_validity @> clock_timestamp()
 for share of d,c,u;
 if not found or new.modality<>'oncology'
  or not lc_private.clinical_documentation_actor_active(new.company_id,new.requesting_branch_id,new.requesting_staff_id)
  or not exists (
   select from lc_private.health_staff_categories h
   where (h.company_id,h.staff_id,h.category_id)=(new.company_id,new.requesting_staff_id,new.requesting_category_id) and h.active
  ) then raise exception 'oncology request requires an effective designation in the same unit' using errcode='23514'; end if;
 return new;
end
$$;
create trigger oncology_center_request_guard before insert or update or delete
 on lc_private.municipal_regulation_requests for each row execute function lc_private.guard_oncology_center_request();

create function lc_private.guard_oncology_center_assignment()
returns trigger language plpgsql security invoker set search_path='' as $$
declare designation uuid;
begin
 select r.oncology_designation_id into designation from lc_private.municipal_regulation_requests r
 where (r.company_id,r.id,r.center_id)=(new.company_id,new.request_id,new.center_id);
 if designation is null then return new; end if;
 perform 1 from lc_private.municipal_oncology_center_designations d
 join lc_private.municipal_regulation_centers c on (c.company_id,c.id,c.branch_id)=(d.company_id,d.center_id,d.branch_id)
 join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(d.company_id,d.branch_id)
 where (d.company_id,d.id,d.center_id)=(new.company_id,designation,new.center_id)
  and c.active and u.active and d.revoked_at is null
  and lower(new.assignment_window)>=d.recorded_at
  and d.effective_validity @> clock_timestamp() and d.effective_validity @> new.assignment_window
 for share of d,c,u;
 if not found then raise exception 'oncology assignment requires an effective designation and a contained window' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zz_oncology_center_assignment_guard before insert or update
 on lc_private.municipal_regulation_assignments for each row execute function lc_private.guard_oncology_center_assignment();

revoke all on function lc_private.guard_oncology_center_designation(),lc_private.guard_oncology_center_request(),
 lc_private.guard_oncology_center_assignment() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_regulation_centers_status with
 (security_invoker=true,security_barrier=true) as
select d.company_id,d.center_id,d.branch_id,d.id as designation_id,d.validity,d.effective_validity,
 d.approval_ref,d.recorded_at,d.revoked_at,
 case when d.revoked_at is not null then 'revoked'
      when not c.active or not u.active then 'inactive'
      when d.effective_validity @> statement_timestamp() then 'effective'
      when statement_timestamp()<lower(d.validity) then 'scheduled'
      else 'expired' end as status
from lc_private.municipal_oncology_center_designations d
join lc_private.municipal_regulation_centers c on (c.company_id,c.id,c.branch_id)=(d.company_id,d.center_id,d.branch_id)
join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(d.company_id,d.branch_id);
revoke all on lc_private.municipal_oncology_regulation_centers_status from public,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.contract_license_revisions,lc_private.contract_license_scope,lc_private.commercial_module_dependencies,lc_private.appointment_residual_access,lc_private.municipal_oncology_deadline_rules,lc_private.municipal_oncology_center_designations,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_oncology_screening_protocols,lc_private.municipal_oncology_screening_campaigns,lc_private.municipal_oncology_screening_cases,lc_private.municipal_oncology_screening_events,lc_private.municipal_oncology_cases,lc_private.municipal_oncology_case_events,lc_private.municipal_specialty_offerings,lc_private.municipal_specialty_cases,lc_private.municipal_specialty_events,lc_private.municipal_telehealth_sessions,lc_private.municipal_telehealth_participants,lc_private.municipal_telehealth_events,lc_private.municipal_nutrition_cases,lc_private.municipal_nutrition_reviews,lc_private.municipal_nutrition_group_actions,lc_private.municipal_school_sites,lc_private.municipal_school_aps_links,lc_private.municipal_school_actions,lc_private.municipal_school_health_followups,lc_private.municipal_oral_care_cases,lc_private.municipal_odontogram_findings,lc_private.municipal_oral_care_events,lc_private.municipal_chronic_enrollments,lc_private.municipal_chronic_reviews,lc_private.municipal_adult_care_enrollments,lc_private.municipal_adult_care_assessments,lc_private.municipal_adult_care_events,lc_private.municipal_child_enrollments,lc_private.municipal_child_assessments,lc_private.municipal_child_followup_events,lc_private.municipal_maternal_episodes,lc_private.municipal_maternal_events,lc_private.municipal_maternal_births,lc_private.municipal_maternal_newborn_links,lc_private.municipal_care_pathways,lc_private.municipal_care_pathway_versions,lc_private.municipal_care_pathway_enrollments,lc_private.municipal_care_pathway_events,lc_private.municipal_aps_units,lc_private.municipal_aps_teams,lc_private.municipal_aps_team_members,lc_private.municipal_aps_team_areas,lc_private.municipal_aps_citizen_links,lc_private.municipal_aps_support_links,lc_private.municipal_acs_assignments,lc_private.municipal_ace_agents,lc_private.municipal_ace_assignments,lc_private.municipal_field_routes,lc_private.municipal_field_visits,lc_private.municipal_visit_locations,lc_private.municipal_execution_settlements,lc_private.municipal_sus_authorization_links,lc_private.municipal_sus_document_requirements,lc_private.municipal_sus_document_evidence,lc_private.municipal_sus_document_events,lc_private.municipal_sus_authorization_item_links,lc_private.municipal_sus_authorization_reviews,lc_private.municipal_attendance_returns,lc_private.municipal_counterreferences,lc_private.municipal_counterreference_followups,lc_private.municipal_booking_evidence,lc_private.municipal_booking_discrepancies,lc_private.municipal_booking_confirmations,lc_private.municipal_contingency_reservations,lc_private.municipal_contingency_releases,lc_private.municipal_contingency_links,lc_private.municipal_contingency_link_revocations,lc_private.municipal_contingency_email_attempts,lc_private.municipal_portal_delegations,lc_private.municipal_portal_revocations,lc_private.municipal_portal_referrals,lc_private.municipal_portal_responses,lc_private.municipal_exchange_contracts,lc_private.municipal_exchange_messages,lc_private.municipal_exchange_attempts,lc_private.municipal_regulation_offers,lc_private.municipal_regulation_quota_balances,lc_private.municipal_regulation_quota_movements,lc_private.municipal_regulation_demand_items,lc_private.municipal_regulation_queue_entries,lc_private.municipal_regulation_queue_withdrawals,lc_private.municipal_regulation_protocols,lc_private.municipal_regulation_protocol_versions,lc_private.municipal_regulation_priority_criteria,lc_private.municipal_regulation_classifications,lc_private.municipal_regulation_complement_requests,lc_private.municipal_regulation_complement_responses,lc_private.municipal_regulation_deadlines,lc_private.municipal_regulation_centers,lc_private.municipal_regulators,lc_private.municipal_regulation_requests,lc_private.municipal_regulation_assignments,lc_private.municipal_regulation_events,lc_private.municipal_offline_operations,lc_private.municipal_epidemiology_monthly,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
begin
 select coalesce(array_agg(n.nspname||'.'||c.relname order by n.nspname,c.relname),array[]::text[]) into actual from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and c.relkind in ('r','p');
 select array(select unnest(expected) except select unnest(actual)) into missing;
 select array(select unnest(actual) except select unnest(expected)) into unexpected;
 select count(*),count(*) filter(where not c.relrowsecurity),count(*) filter(where has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')),count(*) filter(where has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')),count(*) filter(where n.nspname='lc_private' and has_table_privilege('authenticated',c.oid,'SELECT')),count(*) filter(where not exists(select 1 from pg_catalog.pg_constraint k where k.conrelid=c.oid and k.contype='p'))
 into total_count,bad_rls,bad_anon,bad_write,bad_private,bad_pk from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and c.relkind in ('r','p');
 select count(*) into bad_functions from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace where n.nspname='lc_private' and has_function_privilege('anon',p.oid,'EXECUTE');
 select count(*) into bad_constraints from pg_catalog.pg_constraint k join pg_catalog.pg_class c on c.oid=k.conrelid join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and not k.convalidated;
 select count(*) into bad_service from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname='lc_private' and c.relkind in ('r','p') and has_table_privilege('service_role',c.oid,'SELECT');
 select count(*) into bad_indexes from pg_catalog.pg_index i join pg_catalog.pg_class c on c.oid=i.indrelid join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and not i.indisvalid;
 insert into public.integrity_check_results(check_code,result,summary) values
 ('rls_coverage',case when cardinality(missing)+cardinality(unexpected)=0 and bad_rls=0 then 'passed' else 'failed' end,format('Tabelas: %s; sem RLS: %s; faltantes: %s; inesperadas: %s.',total_count,bad_rls,missing,unexpected)),
 ('access_privileges',case when cardinality(missing)+cardinality(unexpected)=0 and bad_anon+bad_write+bad_private+bad_functions+bad_service=0 then 'passed' else 'failed' end,format('Tabelas com acesso anônimo: %s; escrita direta authenticated: %s; leitura privada authenticated: %s; funções privadas executáveis por anon: %s; leitura privada service_role: %s.',bad_anon,bad_write,bad_private,bad_functions,bad_service)),
 ('referential_integrity',case when cardinality(missing)+cardinality(unexpected)=0 and bad_pk+bad_constraints+bad_indexes=0 then 'passed' else 'failed' end,format('Tabelas sem PK: %s; restrições não validadas: %s; índices inválidos: %s. Inspeção de catálogo, não teste funcional.',bad_pk,bad_constraints,bad_indexes));
end;
$function$
;
revoke all on function lc_private.run_integrity_checks() from public,anon,authenticated,service_role;
