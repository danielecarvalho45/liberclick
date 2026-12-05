-- 058 Versioned protocols, human priority classification, complements and explicit deadlines.
create table lc_private.municipal_regulation_protocols(
 company_id uuid not null,id uuid not null default gen_random_uuid(),center_id uuid not null,code text not null check(length(btrim(code))>0),name text not null check(length(btrim(name))>0),
 modality text not null check(modality in ('ambulatory','hospital','urgent','intermunicipal','oncology')),
 primary key(company_id,id),unique(company_id,center_id,code),
 foreign key(company_id,center_id) references lc_private.municipal_regulation_centers(company_id,id)
);
create table lc_private.municipal_regulation_protocol_versions(
 company_id uuid not null,id uuid not null default gen_random_uuid(),protocol_id uuid not null,version_no integer not null check(version_no>0),
 validity daterange not null check(not isempty(validity) and not lower_inf(validity)),source_ref text not null check(length(btrim(source_ref))>0),approval_ref text not null check(length(btrim(approval_ref))>0),
 primary key(company_id,id),unique(company_id,protocol_id,version_no),
 foreign key(company_id,protocol_id) references lc_private.municipal_regulation_protocols(company_id,id),
 exclude using gist(company_id with =,protocol_id with =,validity with &&)
);
create table lc_private.municipal_regulation_priority_criteria(
 company_id uuid not null,id uuid not null default gen_random_uuid(),version_id uuid not null,code text not null check(length(btrim(code))>0),label text not null check(length(btrim(label))>0),
 priority_rank integer not null check(priority_rank>0),criterion_text text not null check(length(btrim(criterion_text))>0),
 primary key(company_id,id),unique(company_id,version_id,code),unique(company_id,id,version_id),
 foreign key(company_id,version_id) references lc_private.municipal_regulation_protocol_versions(company_id,id)
);
create table lc_private.municipal_regulation_classifications(
 company_id uuid not null,id uuid not null default gen_random_uuid(),request_id uuid not null,assignment_id uuid not null,version_id uuid not null,criterion_id uuid not null,
 classified_at timestamptz not null,justification text not null check(length(btrim(justification))>0),
 supersedes_id uuid,
 primary key(company_id,id),unique(company_id,id,request_id),unique(company_id,supersedes_id),
 foreign key(company_id,request_id) references lc_private.municipal_regulation_requests(company_id,id),
 foreign key(company_id,assignment_id) references lc_private.municipal_regulation_assignments(company_id,id),
 foreign key(company_id,criterion_id,version_id) references lc_private.municipal_regulation_priority_criteria(company_id,id,version_id),
 foreign key(company_id,supersedes_id,request_id) references lc_private.municipal_regulation_classifications(company_id,id,request_id)
);
create unique index municipal_reg_initial_class_idx on lc_private.municipal_regulation_classifications(company_id,request_id) where supersedes_id is null;
create index municipal_reg_class_assign_idx on lc_private.municipal_regulation_classifications(company_id,assignment_id);
create index municipal_reg_class_criterion_idx on lc_private.municipal_regulation_classifications(company_id,criterion_id,version_id);
create function lc_private.guard_municipal_reg_classification() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.municipal_regulation_assignments a join lc_private.municipal_regulation_requests q on (q.company_id,q.id)=(a.company_id,a.request_id)
 join lc_private.municipal_regulators r on (r.company_id,r.id)=(a.company_id,a.regulator_id)
 join lc_private.health_professional_registrations h on (h.company_id,h.id,h.staff_id,h.category_id)=(r.company_id,r.registration_id,r.staff_id,r.category_id)
 join lc_private.health_staff_categories sc on (sc.company_id,sc.staff_id,sc.category_id)=(r.company_id,r.staff_id,r.category_id)
 join public.staff_branches sb on (sb.company_id,sb.branch_id,sb.staff_id)=(r.company_id,r.branch_id,r.staff_id)
 join lc_private.municipal_regulation_centers rc on (rc.company_id,rc.id)=(r.company_id,r.center_id)
 join lc_private.municipal_regulation_protocol_versions v on (v.company_id,v.id)=(new.company_id,new.version_id)
 join lc_private.municipal_regulation_protocols p on (p.company_id,p.id)=(v.company_id,v.protocol_id)
 where (a.company_id,a.id,a.request_id)=(new.company_id,new.assignment_id,new.request_id) and a.assignment_window @> new.classified_at
 and p.center_id=q.center_id and p.modality=q.modality and v.validity @> (new.classified_at at time zone 'America/Sao_Paulo')::date
 and r.validity @> (new.classified_at at time zone 'America/Sao_Paulo')::date and h.verification_status='verified' and h.verified_at<=new.classified_at
 and (h.valid_until is null or h.valid_until >= (new.classified_at at time zone 'America/Sao_Paulo')::date) and sc.active and sb.active and rc.active)
 then raise exception 'classification outside valid assignment or protocol' using errcode='23514';end if;
 if new.supersedes_id is not null and not exists(select 1 from lc_private.municipal_regulation_classifications c where (c.company_id,c.id,c.request_id)=(new.company_id,new.supersedes_id,new.request_id) and c.classified_at<new.classified_at) then raise exception 'invalid classification history' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_reg_class_guard before insert on lc_private.municipal_regulation_classifications for each row execute function lc_private.guard_municipal_reg_classification();
create table lc_private.municipal_regulation_complement_requests(
 company_id uuid not null,id uuid not null default gen_random_uuid(),request_id uuid not null,assignment_id uuid not null,requested_at timestamptz not null,
 information_required text not null check(length(btrim(information_required))>0),
 primary key(company_id,id),
 foreign key(company_id,request_id) references lc_private.municipal_regulation_requests(company_id,id),
 foreign key(company_id,assignment_id) references lc_private.municipal_regulation_assignments(company_id,id)
);
create index municipal_reg_comp_request_idx on lc_private.municipal_regulation_complement_requests(company_id,request_id);
create index municipal_reg_comp_assignment_idx on lc_private.municipal_regulation_complement_requests(company_id,assignment_id);
create function lc_private.guard_municipal_reg_complement_request() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.municipal_regulation_assignments a join lc_private.municipal_regulators r on (r.company_id,r.id)=(a.company_id,a.regulator_id) join lc_private.health_professional_registrations h on (h.company_id,h.id)=(r.company_id,r.registration_id) where (a.company_id,a.id,a.request_id)=(new.company_id,new.assignment_id,new.request_id) and a.assignment_window @> new.requested_at and h.verification_status='verified' and h.verified_at<=new.requested_at and (h.valid_until is null or h.valid_until >= (new.requested_at at time zone 'America/Sao_Paulo')::date) and r.validity @> (new.requested_at at time zone 'America/Sao_Paulo')::date) then raise exception 'complement outside valid assignment' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_reg_comp_guard before insert on lc_private.municipal_regulation_complement_requests for each row execute function lc_private.guard_municipal_reg_complement_request();
create table lc_private.municipal_regulation_complement_responses(
 company_id uuid not null,id uuid not null default gen_random_uuid(),complement_id uuid not null,actor_staff_id uuid not null,responded_at timestamptz not null,
 response_text text not null check(length(btrim(response_text))>0),
 primary key(company_id,id),
 foreign key(company_id,complement_id) references lc_private.municipal_regulation_complement_requests(company_id,id),
 foreign key(company_id,actor_staff_id) references public.staff(company_id,id)
);
create index municipal_reg_comp_response_idx on lc_private.municipal_regulation_complement_responses(company_id,complement_id);
create index municipal_reg_comp_actor_idx on lc_private.municipal_regulation_complement_responses(company_id,actor_staff_id);
create function lc_private.guard_municipal_reg_complement_response() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.municipal_regulation_complement_requests c join lc_private.municipal_regulation_requests q on (q.company_id,q.id)=(c.company_id,c.request_id) join public.staff_branches s on (s.company_id,s.branch_id,s.staff_id)=(q.company_id,q.requesting_branch_id,new.actor_staff_id) where (c.company_id,c.id)=(new.company_id,new.complement_id) and new.responded_at>=c.requested_at and s.active) then raise exception 'complement response invalid scope or time' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_reg_comp_response_guard before insert on lc_private.municipal_regulation_complement_responses for each row execute function lc_private.guard_municipal_reg_complement_response();
create table lc_private.municipal_regulation_deadlines(
 company_id uuid not null,id uuid not null default gen_random_uuid(),request_id uuid not null,classification_id uuid not null,
 deadline_kind text not null check(length(btrim(deadline_kind))>0),rule_ref text not null check(length(btrim(rule_ref))>0),
 starts_at timestamptz not null,due_at timestamptz not null check(due_at>starts_at),recorded_at timestamptz not null,
 primary key(company_id,id),unique(company_id,classification_id,deadline_kind),
 foreign key(company_id,classification_id,request_id) references lc_private.municipal_regulation_classifications(company_id,id,request_id)
);
create index municipal_reg_deadline_class_idx on lc_private.municipal_regulation_deadlines(company_id,classification_id,request_id);
create index municipal_reg_deadline_due_idx on lc_private.municipal_regulation_deadlines(company_id,due_at);
create function lc_private.guard_municipal_reg_deadline() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.municipal_regulation_classifications c join lc_private.municipal_regulation_requests q on (q.company_id,q.id)=(c.company_id,c.request_id) where (c.company_id,c.id,c.request_id)=(new.company_id,new.classification_id,new.request_id) and new.recorded_at>=c.classified_at and new.starts_at>=q.requested_at) then raise exception 'deadline invalid chronology' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_reg_deadline_guard before insert on lc_private.municipal_regulation_deadlines for each row execute function lc_private.guard_municipal_reg_deadline();
create function lc_private.prevent_municipal_reg_history_change() returns trigger language plpgsql security invoker set search_path='' as $$
begin raise exception 'regulation record append-only' using errcode='23514';end $$;
create trigger municipal_regulation_protocols_immutable before update or delete on lc_private.municipal_regulation_protocols for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_protocols enable row level security;
revoke all on lc_private.municipal_regulation_protocols from public,anon,authenticated,service_role;
create trigger municipal_regulation_protocol_versions_immutable before update or delete on lc_private.municipal_regulation_protocol_versions for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_protocol_versions enable row level security;
revoke all on lc_private.municipal_regulation_protocol_versions from public,anon,authenticated,service_role;
create trigger municipal_regulation_priority_criteria_immutable before update or delete on lc_private.municipal_regulation_priority_criteria for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_priority_criteria enable row level security;
revoke all on lc_private.municipal_regulation_priority_criteria from public,anon,authenticated,service_role;
create trigger municipal_regulation_classifications_immutable before update or delete on lc_private.municipal_regulation_classifications for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_classifications enable row level security;
revoke all on lc_private.municipal_regulation_classifications from public,anon,authenticated,service_role;
create trigger municipal_regulation_complement_requests_immutable before update or delete on lc_private.municipal_regulation_complement_requests for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_complement_requests enable row level security;
revoke all on lc_private.municipal_regulation_complement_requests from public,anon,authenticated,service_role;
create trigger municipal_regulation_complement_responses_immutable before update or delete on lc_private.municipal_regulation_complement_responses for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_complement_responses enable row level security;
revoke all on lc_private.municipal_regulation_complement_responses from public,anon,authenticated,service_role;
create trigger municipal_regulation_deadlines_immutable before update or delete on lc_private.municipal_regulation_deadlines for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_deadlines enable row level security;
revoke all on lc_private.municipal_regulation_deadlines from public,anon,authenticated,service_role;
revoke all on function lc_private.guard_municipal_reg_classification(),lc_private.guard_municipal_reg_complement_request(),lc_private.guard_municipal_reg_complement_response(),lc_private.guard_municipal_reg_deadline(),lc_private.prevent_municipal_reg_history_change() from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_acs_assignments,lc_private.municipal_ace_agents,lc_private.municipal_ace_assignments,lc_private.municipal_field_routes,lc_private.municipal_field_visits,lc_private.municipal_visit_locations,lc_private.municipal_regulation_protocols,lc_private.municipal_regulation_protocol_versions,lc_private.municipal_regulation_priority_criteria,lc_private.municipal_regulation_classifications,lc_private.municipal_regulation_complement_requests,lc_private.municipal_regulation_complement_responses,lc_private.municipal_regulation_deadlines,lc_private.municipal_regulation_centers,lc_private.municipal_regulators,lc_private.municipal_regulation_requests,lc_private.municipal_regulation_assignments,lc_private.municipal_regulation_events,lc_private.municipal_offline_operations,lc_private.municipal_epidemiology_monthly,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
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
