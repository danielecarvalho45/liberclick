-- 101: document oncology facility designations without duplicating CNES or provider records.
create table lc_private.municipal_oncology_facility_designations (
 company_id uuid not null,
 id uuid not null default gen_random_uuid(),
 recording_branch_id uuid not null,
 facility_company_id uuid not null,
 facility_branch_id uuid not null,
 provider_credential_id uuid,
 designation_kind text not null check(designation_kind in ('UNACON','CACON')),
 official_act_ref text not null check(length(btrim(official_act_ref))>0),
 validity daterange not null check(not isempty(validity) and not lower_inf(validity)
  and isfinite(lower(validity)) and (upper_inf(validity) or isfinite(upper(validity)))),
 recorded_by_staff_id uuid not null,
 recorded_at timestamptz not null default now(),
 ended_on date,
 end_act_ref text,
 ended_by_staff_id uuid,
 end_recorded_at timestamptz,
 effective_validity daterange generated always as (
  case when ended_on is null then validity
       when ended_on=lower(validity) then 'empty'::daterange
       else daterange(lower(validity),ended_on,'[)') end
 ) stored,
 primary key(company_id,id),
 foreign key(company_id,recording_branch_id) references lc_private.municipal_health_units(company_id,branch_id),
 foreign key(facility_company_id,facility_branch_id) references lc_private.sus_facilities(company_id,branch_id),
 foreign key(company_id,provider_credential_id,facility_company_id,facility_branch_id)
  references lc_private.municipal_provider_credentials(company_id,id,partner_company_id,partner_branch_id),
 foreign key(company_id,recording_branch_id,recorded_by_staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,recording_branch_id,ended_by_staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 check ((facility_company_id=company_id)=(provider_credential_id is null)),
 check (
  num_nonnulls(ended_on,end_act_ref,ended_by_staff_id,end_recorded_at)=0
  or (num_nonnulls(ended_on,end_act_ref,ended_by_staff_id,end_recorded_at)=4
   and length(btrim(end_act_ref))>0 and isfinite(ended_on) and validity @> ended_on
   and end_recorded_at>=recorded_at)
 ),
 exclude using gist(company_id with =,facility_company_id with =,facility_branch_id with =,effective_validity with &&)
);
create index oncology_facility_registry_site_idx
 on lc_private.municipal_oncology_facility_designations(facility_company_id,facility_branch_id);
create index oncology_facility_registry_credential_idx
 on lc_private.municipal_oncology_facility_designations(company_id,provider_credential_id,facility_company_id,facility_branch_id)
 where provider_credential_id is not null;
create index oncology_facility_registry_actor_idx
 on lc_private.municipal_oncology_facility_designations(company_id,recording_branch_id,recorded_by_staff_id);
create index oncology_facility_registry_end_actor_idx
 on lc_private.municipal_oncology_facility_designations(company_id,recording_branch_id,ended_by_staff_id)
 where ended_by_staff_id is not null;

create function lc_private.guard_oncology_facility_designation()
returns trigger language plpgsql security invoker set search_path='' as $$
declare actor uuid;
begin
 if tg_op='DELETE' then
  raise exception 'oncology facility designation history is immutable' using errcode='23514';
 elsif tg_op='INSERT' then
  if num_nonnulls(new.ended_on,new.end_act_ref,new.ended_by_staff_id,new.end_recorded_at)<>0 then
   raise exception 'oncology facility ending requires a separate act' using errcode='23514';
  end if;
  new.recorded_at:=clock_timestamp();
  actor:=new.recorded_by_staff_id;
  if new.facility_company_id=new.company_id then
   if not exists (select from lc_private.municipal_health_units u
    where (u.company_id,u.branch_id)=(new.facility_company_id,new.facility_branch_id)) then
    raise exception 'local oncology facility requires a municipal unit' using errcode='23514';
   end if;
  elsif not exists (
   select from lc_private.municipal_provider_credentials c
   join lc_private.municipal_institutional_links l on (l.company_id,l.id)=(c.company_id,c.link_id)
   where (c.company_id,c.id,c.partner_company_id,c.partner_branch_id)=
    (new.company_id,new.provider_credential_id,new.facility_company_id,new.facility_branch_id)
    and l.status='active'
  ) then raise exception 'external oncology facility requires its exact institutional credential' using errcode='23514'; end if;
 else
  if old.end_recorded_at is not null or new.ended_on is null or new.ended_by_staff_id is null
    or (to_jsonb(new)-array['ended_on','end_act_ref','ended_by_staff_id','end_recorded_at','effective_validity'])
       is distinct from
       (to_jsonb(old)-array['ended_on','end_act_ref','ended_by_staff_id','end_recorded_at','effective_validity']) then
   raise exception 'oncology facility designation history is immutable except documented ending' using errcode='23514';
  end if;
  new.end_recorded_at:=clock_timestamp();
  actor:=new.ended_by_staff_id;
 end if;
 if not exists (
  select from lc_private.municipal_health_units u
  join public.staff_branches b on (b.company_id,b.branch_id)=(u.company_id,u.branch_id)
  join public.staff s on (s.company_id,s.id)=(b.company_id,b.staff_id)
  where (u.company_id,u.branch_id,b.staff_id)=(new.company_id,new.recording_branch_id,actor)
   and u.active and b.active and s.active
 ) then raise exception 'oncology facility designation requires an active actor in the recording unit' using errcode='23514'; end if;
 return new;
end
$$;
create trigger oncology_facility_designation_guard before insert or update or delete
 on lc_private.municipal_oncology_facility_designations for each row
 execute function lc_private.guard_oncology_facility_designation();
alter table lc_private.municipal_oncology_facility_designations enable row level security;
revoke all on lc_private.municipal_oncology_facility_designations from public,anon,authenticated,service_role;
revoke all on function lc_private.guard_oncology_facility_designation() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_facility_designation_status
with (security_invoker=true,security_barrier=true) as
select d.company_id,d.recording_branch_id,d.id,d.facility_company_id,d.facility_branch_id,f.cnes,d.designation_kind,
 d.official_act_ref,d.validity,d.effective_validity,d.ended_on,d.provider_credential_id,
 case when d.ended_on<=today.day then 'ended'
      when today.day<lower(d.validity) then 'scheduled'
      when d.effective_validity @> today.day then 'effective'
      else 'expired' end as document_status,
 case when d.provider_credential_id is null then
  case when coalesce(u.active,false) then 'local_unit_active' else 'local_unit_unavailable' end
 else case when l.status='active' and c.valid_from<=today.day
             and (c.valid_until is null or c.valid_until>=today.day)
             and accreditation.status='approved'
            then 'provider_credential_current' else 'provider_credential_unavailable' end
 end as network_status
from lc_private.municipal_oncology_facility_designations d
join lc_private.sus_facilities f on (f.company_id,f.branch_id)=(d.facility_company_id,d.facility_branch_id)
left join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(d.facility_company_id,d.facility_branch_id)
left join lc_private.municipal_provider_credentials c on (c.company_id,c.id)=(d.company_id,d.provider_credential_id)
left join lc_private.municipal_institutional_links l on (l.company_id,l.id)=(c.company_id,c.link_id)
left join lateral (
 select e.status from lc_private.municipal_provider_events e
 where (e.company_id,e.credential_id)=(c.company_id,c.id) and e.recorded_at<=statement_timestamp()
 order by e.recorded_at desc,e.id desc limit 1
) accreditation on true
cross join lateral (select (statement_timestamp() at time zone 'America/Sao_Paulo')::date as day) today;
revoke all on lc_private.municipal_oncology_facility_designation_status from public,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.contract_license_revisions,lc_private.contract_license_scope,lc_private.commercial_module_dependencies,lc_private.appointment_residual_access,lc_private.municipal_oncology_deadline_rules,lc_private.municipal_oncology_center_designations,lc_private.municipal_oncology_facility_designations,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_oncology_screening_protocols,lc_private.municipal_oncology_screening_campaigns,lc_private.municipal_oncology_screening_cases,lc_private.municipal_oncology_screening_events,lc_private.municipal_oncology_cases,lc_private.municipal_oncology_case_events,lc_private.municipal_specialty_offerings,lc_private.municipal_specialty_cases,lc_private.municipal_specialty_events,lc_private.municipal_telehealth_sessions,lc_private.municipal_telehealth_participants,lc_private.municipal_telehealth_events,lc_private.municipal_nutrition_cases,lc_private.municipal_nutrition_reviews,lc_private.municipal_nutrition_group_actions,lc_private.municipal_school_sites,lc_private.municipal_school_aps_links,lc_private.municipal_school_actions,lc_private.municipal_school_health_followups,lc_private.municipal_oral_care_cases,lc_private.municipal_odontogram_findings,lc_private.municipal_oral_care_events,lc_private.municipal_chronic_enrollments,lc_private.municipal_chronic_reviews,lc_private.municipal_adult_care_enrollments,lc_private.municipal_adult_care_assessments,lc_private.municipal_adult_care_events,lc_private.municipal_child_enrollments,lc_private.municipal_child_assessments,lc_private.municipal_child_followup_events,lc_private.municipal_maternal_episodes,lc_private.municipal_maternal_events,lc_private.municipal_maternal_births,lc_private.municipal_maternal_newborn_links,lc_private.municipal_care_pathways,lc_private.municipal_care_pathway_versions,lc_private.municipal_care_pathway_enrollments,lc_private.municipal_care_pathway_events,lc_private.municipal_aps_units,lc_private.municipal_aps_teams,lc_private.municipal_aps_team_members,lc_private.municipal_aps_team_areas,lc_private.municipal_aps_citizen_links,lc_private.municipal_aps_support_links,lc_private.municipal_acs_assignments,lc_private.municipal_ace_agents,lc_private.municipal_ace_assignments,lc_private.municipal_field_routes,lc_private.municipal_field_visits,lc_private.municipal_visit_locations,lc_private.municipal_execution_settlements,lc_private.municipal_sus_authorization_links,lc_private.municipal_sus_document_requirements,lc_private.municipal_sus_document_evidence,lc_private.municipal_sus_document_events,lc_private.municipal_sus_authorization_item_links,lc_private.municipal_sus_authorization_reviews,lc_private.municipal_attendance_returns,lc_private.municipal_counterreferences,lc_private.municipal_counterreference_followups,lc_private.municipal_booking_evidence,lc_private.municipal_booking_discrepancies,lc_private.municipal_booking_confirmations,lc_private.municipal_contingency_reservations,lc_private.municipal_contingency_releases,lc_private.municipal_contingency_links,lc_private.municipal_contingency_link_revocations,lc_private.municipal_contingency_email_attempts,lc_private.municipal_portal_delegations,lc_private.municipal_portal_revocations,lc_private.municipal_portal_referrals,lc_private.municipal_portal_responses,lc_private.municipal_exchange_contracts,lc_private.municipal_exchange_messages,lc_private.municipal_exchange_attempts,lc_private.municipal_regulation_offers,lc_private.municipal_regulation_quota_balances,lc_private.municipal_regulation_quota_movements,lc_private.municipal_regulation_demand_items,lc_private.municipal_regulation_queue_entries,lc_private.municipal_regulation_queue_withdrawals,lc_private.municipal_regulation_protocols,lc_private.municipal_regulation_protocol_versions,lc_private.municipal_regulation_priority_criteria,lc_private.municipal_regulation_classifications,lc_private.municipal_regulation_complement_requests,lc_private.municipal_regulation_complement_responses,lc_private.municipal_regulation_deadlines,lc_private.municipal_regulation_centers,lc_private.municipal_regulators,lc_private.municipal_regulation_requests,lc_private.municipal_regulation_assignments,lc_private.municipal_regulation_events,lc_private.municipal_offline_operations,lc_private.municipal_epidemiology_monthly,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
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
