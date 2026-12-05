-- 045 Death confirmation and correction ledger; no operational side effects.
create table lc_private.municipal_death_reports (
 company_id uuid not null,
 id uuid not null default gen_random_uuid(),
 citizen_id uuid not null,
 branch_id uuid not null,
 reporter_staff_id uuid not null,
 source_kind text not null check(source_kind in ('sim','cadsus','hospital','municipal_surveillance','authorized_professional')),
 source_ref text not null check(length(btrim(source_ref))>0),
 evidence_ref uuid not null,
 death_date date not null,
 recorded_at timestamptz not null default now(),
 primary key(company_id,id),
 unique(company_id,id,citizen_id),
 unique(company_id,source_kind,source_ref),
 check(death_date <= (recorded_at at time zone 'America/Sao_Paulo')::date),
 foreign key(company_id,citizen_id) references lc_private.municipal_citizens(company_id,id),
 foreign key(company_id,branch_id) references lc_private.municipal_health_units(company_id,branch_id),
 foreign key(company_id,branch_id,reporter_staff_id) references public.staff_branches(company_id,branch_id,staff_id)
);
create index municipal_death_report_citizen_idx on lc_private.municipal_death_reports(company_id,citizen_id);
create index municipal_death_report_staff_idx on lc_private.municipal_death_reports(company_id,branch_id,reporter_staff_id);
create table lc_private.municipal_death_decisions (
 company_id uuid not null,
 id uuid not null default gen_random_uuid(),
 report_id uuid not null,
 citizen_id uuid not null,
 branch_id uuid not null,
 decision_staff_id uuid not null,
 kind text not null check(kind in ('confirmed','rejected','rectified')),
 confirmation_id uuid,
 confirmation_kind text generated always as (case when confirmation_id is not null then 'confirmed'::text else null::text end) stored,
 identity_checked boolean not null default false,
 evidence_checked boolean not null default false,
 justification text not null check(length(btrim(justification))>0),
 decided_at timestamptz not null default now(),
 primary key(company_id,id),
 unique(company_id,id,report_id,citizen_id,kind),
 unique(company_id,id,kind),
 check((kind='rectified')=(confirmation_id is not null)),
 check(kind='rejected' or (identity_checked and evidence_checked)),
 foreign key(company_id,report_id,citizen_id) references lc_private.municipal_death_reports(company_id,id,citizen_id),
 foreign key(company_id,branch_id) references lc_private.municipal_health_units(company_id,branch_id),
 foreign key(company_id,branch_id,decision_staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,confirmation_id,report_id,citizen_id,confirmation_kind) references lc_private.municipal_death_decisions(company_id,id,report_id,citizen_id,kind)
);
create unique index municipal_death_initial_decision_idx on lc_private.municipal_death_decisions(company_id,report_id) where kind in ('confirmed','rejected');
create unique index municipal_death_rectification_idx on lc_private.municipal_death_decisions(company_id,confirmation_id) where kind='rectified';
create index municipal_death_decision_citizen_idx on lc_private.municipal_death_decisions(company_id,citizen_id,kind);
create index municipal_death_decision_staff_idx on lc_private.municipal_death_decisions(company_id,branch_id,decision_staff_id);
create index municipal_death_decision_report_idx on lc_private.municipal_death_decisions(company_id,report_id,citizen_id);
create table lc_private.municipal_death_outbox (
 company_id uuid not null,
 decision_id uuid not null,
 event_kind text not null check(event_kind in ('confirmed','rectified')),
 created_at timestamptz not null default now(),
 primary key(company_id,decision_id),
 foreign key(company_id,decision_id,event_kind) references lc_private.municipal_death_decisions(company_id,id,kind)
);
create function lc_private.guard_municipal_death_decision() returns trigger language plpgsql security invoker set search_path='' as $$
declare report_time timestamptz; prior_time timestamptz;
begin
 perform 1 from lc_private.municipal_citizens where company_id=new.company_id and id=new.citizen_id for update;
 select recorded_at into report_time from lc_private.municipal_death_reports where company_id=new.company_id and id=new.report_id and citizen_id=new.citizen_id;
 if report_time is null or new.decided_at<report_time then raise exception 'invalid death report chronology' using errcode='23514';end if;
 if new.kind='confirmed' and exists(select 1 from lc_private.municipal_death_decisions d where d.company_id=new.company_id and d.citizen_id=new.citizen_id and d.kind='confirmed' and not exists(select 1 from lc_private.municipal_death_decisions x where x.company_id=d.company_id and x.confirmation_id=d.id and x.kind='rectified')) then raise exception 'active death confirmation exists' using errcode='23514';end if;
 if new.kind='rectified' then
 select decided_at into prior_time from lc_private.municipal_death_decisions where company_id=new.company_id and id=new.confirmation_id and report_id=new.report_id and citizen_id=new.citizen_id and kind='confirmed';
 if prior_time is null or new.decided_at<prior_time then raise exception 'invalid rectification chronology' using errcode='23514';end if;
 end if;
 return new;
end $$;
create function lc_private.emit_municipal_death_event() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.kind in ('confirmed','rectified') then insert into lc_private.municipal_death_outbox(company_id,decision_id,event_kind) values(new.company_id,new.id,new.kind);end if;
 return new;
end $$;
create function lc_private.prevent_municipal_death_history_change() returns trigger language plpgsql security invoker set search_path='' as $$ begin raise exception 'death history is append-only' using errcode='23514';end $$;
create trigger municipal_death_decision_guard before insert on lc_private.municipal_death_decisions for each row execute function lc_private.guard_municipal_death_decision();
create trigger municipal_death_event_emit after insert on lc_private.municipal_death_decisions for each row execute function lc_private.emit_municipal_death_event();
create trigger municipal_death_reports_immutable before update or delete on lc_private.municipal_death_reports for each row execute function lc_private.prevent_municipal_death_history_change();
alter table lc_private.municipal_death_reports enable row level security;
revoke all on lc_private.municipal_death_reports from public,anon,authenticated,service_role;
create trigger municipal_death_decisions_immutable before update or delete on lc_private.municipal_death_decisions for each row execute function lc_private.prevent_municipal_death_history_change();
alter table lc_private.municipal_death_decisions enable row level security;
revoke all on lc_private.municipal_death_decisions from public,anon,authenticated,service_role;
create trigger municipal_death_outbox_immutable before update or delete on lc_private.municipal_death_outbox for each row execute function lc_private.prevent_municipal_death_history_change();
alter table lc_private.municipal_death_outbox enable row level security;
revoke all on lc_private.municipal_death_outbox from public,anon,authenticated,service_role;
revoke all on function lc_private.guard_municipal_death_decision(),lc_private.emit_municipal_death_event(),lc_private.prevent_municipal_death_history_change() from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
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
