-- 053 ACS territorial workforce foundation.
alter table lc_private.municipal_coverage_areas add constraint municipal_coverage_area_branch_key unique(company_id,id,branch_id);
alter table lc_private.municipal_microarea_boundaries add constraint municipal_microarea_boundary_scope_key unique(company_id,id,microarea_id,area_id);
create table lc_private.municipal_territorial_teams (
 company_id uuid not null,
 id uuid not null default gen_random_uuid(),
 branch_id uuid not null,
 code text not null check(length(btrim(code))>0),
 name text not null check(length(btrim(name))>0),
 team_kind text not null check(team_kind in ('primary_care','surveillance','integrated')),
 active boolean not null default true,
 primary key(company_id,id),
 unique(company_id,code),
 unique(company_id,id,branch_id),
 foreign key(company_id,branch_id) references lc_private.municipal_health_units(company_id,branch_id)
);
create index municipal_territorial_team_branch_idx on lc_private.municipal_territorial_teams(company_id,branch_id);
create table lc_private.municipal_acs_agents (
 company_id uuid not null references lc_private.municipal_health_authorities(company_id),
 staff_id uuid not null,
 category_id uuid not null,
 qualification_ref text not null check(length(btrim(qualification_ref))>0),
 recorded_at timestamptz not null default now(),
 primary key(company_id,staff_id),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id)
);
create index municipal_acs_category_idx on lc_private.municipal_acs_agents(company_id,staff_id,category_id);
create table lc_private.municipal_acs_assignments (
 company_id uuid not null,
 id uuid not null default gen_random_uuid(),
 staff_id uuid not null,
 team_id uuid not null,
 branch_id uuid not null,
 area_id uuid not null,
 microarea_id uuid not null,
 microarea_boundary_id uuid not null,
 assignment_kind text not null check(assignment_kind in ('primary','substitute')),
 validity daterange not null,
 act_ref text not null check(length(btrim(act_ref))>0),
 recorded_at timestamptz not null default now(),
 primary key(company_id,id),
 check(not isempty(validity) and not lower_inf(validity)),
 foreign key(company_id,staff_id) references lc_private.municipal_acs_agents(company_id,staff_id),
 foreign key(company_id,team_id,branch_id) references lc_private.municipal_territorial_teams(company_id,id,branch_id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,area_id,branch_id) references lc_private.municipal_coverage_areas(company_id,id,branch_id),
 foreign key(company_id,microarea_boundary_id,microarea_id,area_id) references lc_private.municipal_microarea_boundaries(company_id,id,microarea_id,area_id),
 exclude using gist(company_id extensions.gist_uuid_ops with =,microarea_id extensions.gist_uuid_ops with =,validity with &&) where (assignment_kind='primary'),
 exclude using gist(company_id extensions.gist_uuid_ops with =,staff_id extensions.gist_uuid_ops with =,microarea_id extensions.gist_uuid_ops with =,validity with &&)
);
create index municipal_acs_assignment_team_idx on lc_private.municipal_acs_assignments(company_id,team_id,branch_id);
create index municipal_acs_assignment_staff_idx on lc_private.municipal_acs_assignments(company_id,branch_id,staff_id);
create index municipal_acs_assignment_area_idx on lc_private.municipal_acs_assignments(company_id,area_id,branch_id);
create index municipal_acs_assignment_boundary_idx on lc_private.municipal_acs_assignments(company_id,microarea_boundary_id,microarea_id,area_id);
create function lc_private.guard_municipal_acs_assignment() returns trigger language plpgsql security invoker set search_path='' as $$
declare v daterange; p text; k text; enabled boolean;
begin
 select b.validity,m.purpose into v,p from lc_private.municipal_microarea_boundaries b join lc_private.municipal_microareas m on m.company_id=b.company_id and m.id=b.microarea_id where b.company_id=new.company_id and b.id=new.microarea_boundary_id and b.microarea_id=new.microarea_id and b.area_id=new.area_id;
 select team_kind,active into k,enabled from lc_private.municipal_territorial_teams where company_id=new.company_id and id=new.team_id and branch_id=new.branch_id;
 if v is null or not(v @> new.validity) or p not in ('acs','shared') or k is null or k not in ('primary_care','integrated') or not enabled then raise exception 'incompatible ACS territory, team or period' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_acs_assignment_guard before insert or update on lc_private.municipal_acs_assignments for each row execute function lc_private.guard_municipal_acs_assignment();
revoke all on function lc_private.guard_municipal_acs_assignment() from public,anon,authenticated,service_role;
alter table lc_private.municipal_territorial_teams enable row level security;
revoke all on lc_private.municipal_territorial_teams from public,anon,authenticated,service_role;
alter table lc_private.municipal_acs_agents enable row level security;
revoke all on lc_private.municipal_acs_agents from public,anon,authenticated,service_role;
alter table lc_private.municipal_acs_assignments enable row level security;
revoke all on lc_private.municipal_acs_assignments from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_acs_assignments,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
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
