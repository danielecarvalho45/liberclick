-- 057 Municipal medical regulation foundation; no clinical decision automation.
create table lc_private.municipal_regulation_centers(
 company_id uuid not null,id uuid not null default gen_random_uuid(),branch_id uuid not null,
 code text not null check(length(btrim(code))>0),name text not null check(length(btrim(name))>0),active boolean not null default true,
 primary key(company_id,id),unique(company_id,code),unique(company_id,id,branch_id),
 foreign key(company_id,branch_id) references lc_private.municipal_health_units(company_id,branch_id)
);
create index municipal_reg_center_branch_idx on lc_private.municipal_regulation_centers(company_id,branch_id);
create table lc_private.municipal_regulators(
 company_id uuid not null,id uuid not null default gen_random_uuid(),center_id uuid not null,branch_id uuid not null,
 staff_id uuid not null,category_id uuid not null,registration_id uuid not null,
 validity daterange not null check(not isempty(validity) and not lower_inf(validity)),
 appointment_ref text not null check(length(btrim(appointment_ref))>0),
 primary key(company_id,id),unique(company_id,id,center_id),
 foreign key(company_id,center_id,branch_id) references lc_private.municipal_regulation_centers(company_id,id,branch_id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 foreign key(company_id,registration_id) references lc_private.health_professional_registrations(company_id,id),
 exclude using gist(company_id with =,center_id with =,staff_id with =,validity with &&)
);
create index municipal_regulator_center_idx on lc_private.municipal_regulators(company_id,center_id,branch_id);
create index municipal_regulator_staff_idx on lc_private.municipal_regulators(company_id,branch_id,staff_id);
create index municipal_regulator_category_idx on lc_private.municipal_regulators(company_id,staff_id,category_id);
create index municipal_regulator_registration_idx on lc_private.municipal_regulators(company_id,registration_id);
create function lc_private.guard_municipal_regulator() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.health_professional_registrations r join lc_private.health_registration_authorities a on (a.company_id,a.id)=(r.company_id,r.authority_id) join lc_private.health_staff_categories c on (c.company_id,c.staff_id,c.category_id)=(r.company_id,r.staff_id,r.category_id) join public.staff_branches b on (b.company_id,b.staff_id,b.branch_id)=(new.company_id,new.staff_id,new.branch_id) where (r.company_id,r.id,r.staff_id,r.category_id)=(new.company_id,new.registration_id,new.staff_id,new.category_id) and r.verification_status='verified' and upper(a.code)='CRM' and c.active and b.active and r.verified_at is not null and (r.valid_until is null or (not upper_inf(new.validity) and upper(new.validity)-1<=r.valid_until))) then raise exception 'regulator registration or assignment invalid' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_regulator_guard before insert or update on lc_private.municipal_regulators for each row execute function lc_private.guard_municipal_regulator();
create table lc_private.municipal_regulation_requests(
 company_id uuid not null,id uuid not null default gen_random_uuid(),center_id uuid not null,citizen_id uuid not null,
 requesting_branch_id uuid not null,requesting_staff_id uuid not null,requesting_category_id uuid not null,service_id uuid not null,
 modality text not null check(modality in ('ambulatory','hospital','urgent','intermunicipal','oncology')),
 request_key uuid not null,requested_at timestamptz not null default now(),clinical_justification text not null check(length(btrim(clinical_justification))>0),
 primary key(company_id,id),unique(company_id,request_key),unique(company_id,id,center_id),
 foreign key(company_id,center_id) references lc_private.municipal_regulation_centers(company_id,id),
 foreign key(company_id,citizen_id) references lc_private.municipal_citizens(company_id,id),
 foreign key(company_id,requesting_branch_id) references lc_private.municipal_health_units(company_id,branch_id),
 foreign key(company_id,requesting_branch_id,requesting_staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,requesting_staff_id,requesting_category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 foreign key(company_id,service_id) references public.services(company_id,id)
);
create index municipal_reg_req_center_idx on lc_private.municipal_regulation_requests(company_id,center_id);
create index municipal_reg_req_citizen_idx on lc_private.municipal_regulation_requests(company_id,citizen_id);
create index municipal_reg_req_staff_idx on lc_private.municipal_regulation_requests(company_id,requesting_branch_id,requesting_staff_id);
create index municipal_reg_req_category_idx on lc_private.municipal_regulation_requests(company_id,requesting_staff_id,requesting_category_id);
create index municipal_reg_req_service_idx on lc_private.municipal_regulation_requests(company_id,service_id);
create table lc_private.municipal_regulation_assignments(
 company_id uuid not null,id uuid not null default gen_random_uuid(),request_id uuid not null,center_id uuid not null,regulator_id uuid not null,
 assigned_by uuid not null,assignment_window tstzrange not null check(not isempty(assignment_window) and not lower_inf(assignment_window) and lower_inc(assignment_window) and not upper_inc(assignment_window)),
 reason text not null check(length(btrim(reason))>0),
 primary key(company_id,id),
 foreign key(company_id,request_id,center_id) references lc_private.municipal_regulation_requests(company_id,id,center_id),
 foreign key(company_id,regulator_id,center_id) references lc_private.municipal_regulators(company_id,id,center_id),
 foreign key(company_id,assigned_by) references public.staff(company_id,id),
 exclude using gist(company_id with =,request_id with =,assignment_window with &&)
);
create index municipal_reg_assign_request_idx on lc_private.municipal_regulation_assignments(company_id,request_id,center_id);
create index municipal_reg_assign_regulator_idx on lc_private.municipal_regulation_assignments(company_id,regulator_id,center_id);
create index municipal_reg_assign_actor_idx on lc_private.municipal_regulation_assignments(company_id,assigned_by);
create function lc_private.guard_municipal_regulation_assignment() returns trigger language plpgsql security invoker set search_path='' as $$
declare v daterange; b uuid; requested timestamptz; registration uuid; s uuid; c uuid;
begin
 select validity,branch_id,registration_id,staff_id,category_id into v,b,registration,s,c from lc_private.municipal_regulators where (company_id,id,center_id)=(new.company_id,new.regulator_id,new.center_id);
 select requested_at into requested from lc_private.municipal_regulation_requests where (company_id,id,center_id)=(new.company_id,new.request_id,new.center_id);
 if v is null or requested is null or lower(new.assignment_window)<requested or not(v @> (lower(new.assignment_window) at time zone 'America/Sao_Paulo')::date) or (upper_inf(new.assignment_window) and not upper_inf(v)) or (not upper_inf(new.assignment_window) and not(v @> ((upper(new.assignment_window)-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date)) then raise exception 'assignment outside request or regulator validity' using errcode='23514';end if;
 if not exists(select 1 from public.staff_branches where (company_id,branch_id,staff_id)=(new.company_id,b,new.assigned_by) and active) or not exists(select 1 from lc_private.health_professional_registrations r join lc_private.health_staff_categories sc on (sc.company_id,sc.staff_id,sc.category_id)=(r.company_id,r.staff_id,r.category_id) join public.staff_branches sb on (sb.company_id,sb.staff_id,sb.branch_id)=(r.company_id,r.staff_id,b) join lc_private.municipal_regulation_centers rc on (rc.company_id,rc.id)=(new.company_id,new.center_id) where (r.company_id,r.id,r.staff_id,r.category_id)=(new.company_id,registration,s,c) and r.verification_status='verified' and sc.active and sb.active and rc.active and (r.valid_until is null or (not upper_inf(new.assignment_window) and ((upper(new.assignment_window)-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date<=r.valid_until))) then raise exception 'assignment actor or regulator inactive' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_regulation_assignment_guard before insert or update on lc_private.municipal_regulation_assignments for each row execute function lc_private.guard_municipal_regulation_assignment();
create table lc_private.municipal_regulation_events(
 company_id uuid not null,id uuid not null default gen_random_uuid(),request_id uuid not null,actor_staff_id uuid not null,
 event_kind text not null check(event_kind in ('received','distributed','redistributed','under_review','complement_requested','complement_received','withdrawal_requested','administrative_note')),
 event_at timestamptz not null default now(),note text check(note is null or length(btrim(note))>0),
 primary key(company_id,id),
 foreign key(company_id,request_id) references lc_private.municipal_regulation_requests(company_id,id),
 foreign key(company_id,actor_staff_id) references public.staff(company_id,id)
);
create index municipal_reg_event_request_idx on lc_private.municipal_regulation_events(company_id,request_id,event_at);
create index municipal_reg_event_actor_idx on lc_private.municipal_regulation_events(company_id,actor_staff_id);
create function lc_private.guard_municipal_regulation_event() returns trigger language plpgsql security invoker set search_path='' as $$
declare t timestamptz; b uuid; cb uuid;
begin
 if tg_op<>'INSERT' then raise exception 'regulation history append-only' using errcode='23514';end if;
 select r.requested_at,r.requesting_branch_id,c.branch_id into t,b,cb from lc_private.municipal_regulation_requests r join lc_private.municipal_regulation_centers c on (c.company_id,c.id)=(r.company_id,r.center_id) where (r.company_id,r.id)=(new.company_id,new.request_id);
 if t is null or new.event_at<t or not exists(select 1 from public.staff_branches s where s.company_id=new.company_id and s.staff_id=new.actor_staff_id and s.branch_id in (b,cb) and s.active) then raise exception 'regulation event invalid scope or time' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_regulation_event_guard before insert or update or delete on lc_private.municipal_regulation_events for each row execute function lc_private.guard_municipal_regulation_event();
revoke all on function lc_private.guard_municipal_regulator(),lc_private.guard_municipal_regulation_assignment(),lc_private.guard_municipal_regulation_event() from public,anon,authenticated,service_role;
alter table lc_private.municipal_regulation_centers enable row level security;
revoke all on lc_private.municipal_regulation_centers from public,anon,authenticated,service_role;
alter table lc_private.municipal_regulators enable row level security;
revoke all on lc_private.municipal_regulators from public,anon,authenticated,service_role;
alter table lc_private.municipal_regulation_requests enable row level security;
revoke all on lc_private.municipal_regulation_requests from public,anon,authenticated,service_role;
alter table lc_private.municipal_regulation_assignments enable row level security;
revoke all on lc_private.municipal_regulation_assignments from public,anon,authenticated,service_role;
alter table lc_private.municipal_regulation_events enable row level security;
revoke all on lc_private.municipal_regulation_events from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_acs_assignments,lc_private.municipal_ace_agents,lc_private.municipal_ace_assignments,lc_private.municipal_field_routes,lc_private.municipal_field_visits,lc_private.municipal_visit_locations,lc_private.municipal_regulation_centers,lc_private.municipal_regulators,lc_private.municipal_regulation_requests,lc_private.municipal_regulation_assignments,lc_private.municipal_regulation_events,lc_private.municipal_offline_operations,lc_private.municipal_epidemiology_monthly,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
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
