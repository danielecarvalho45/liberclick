-- 060 Regulated supply and quota allocation; no individual reservations.
create table lc_private.municipal_regulation_offers(
 company_id uuid not null,id uuid not null default gen_random_uuid(),center_id uuid not null,service_id uuid not null,
 own_branch_id uuid,credential_id uuid,specialty_category_id uuid,specialty_id uuid,
 period daterange not null check(not isempty(period) and not lower_inf(period) and not upper_inf(period)),
 capacity integer not null check(capacity>0),unallocated integer not null check(unallocated>=0 and unallocated<=capacity),
 source_ref text not null check(length(btrim(source_ref))>0),recorded_at timestamptz not null default now(),
 primary key(company_id,id),
 check(num_nonnulls(own_branch_id,credential_id)=1),check((specialty_category_id is null)=(specialty_id is null)),
 foreign key(company_id,center_id) references lc_private.municipal_regulation_centers(company_id,id),
 foreign key(company_id,service_id) references public.services(company_id,id),
 foreign key(company_id,own_branch_id,service_id) references lc_private.municipal_health_services(company_id,branch_id,service_id),
 foreign key(company_id,credential_id,service_id) references lc_private.municipal_provider_services(company_id,credential_id,service_id),
 foreign key(company_id,specialty_category_id,specialty_id) references lc_private.health_specialties(company_id,category_id,id),
 exclude using gist(company_id with =,own_branch_id with =,service_id with =,period with &&) where(own_branch_id is not null),
 exclude using gist(company_id with =,credential_id with =,service_id with =,period with &&) where(credential_id is not null)
);
create index municipal_reg_offer_center_idx on lc_private.municipal_regulation_offers(company_id,center_id);
create index municipal_reg_offer_service_idx on lc_private.municipal_regulation_offers(company_id,service_id);
create index municipal_reg_offer_own_idx on lc_private.municipal_regulation_offers(company_id,own_branch_id,service_id);
create index municipal_reg_offer_partner_idx on lc_private.municipal_regulation_offers(company_id,credential_id,service_id);
create index municipal_reg_offer_specialty_idx on lc_private.municipal_regulation_offers(company_id,specialty_category_id,specialty_id);
create function lc_private.guard_municipal_reg_offer() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='DELETE' then raise exception 'offer cannot be deleted' using errcode='23514';end if;
 if tg_op='UPDATE' then
 if pg_trigger_depth()<2 or (to_jsonb(new)-'unallocated') is distinct from (to_jsonb(old)-'unallocated') then raise exception 'offer immutable except quota ledger' using errcode='23514';end if;
 return new;end if;
 if new.unallocated<>new.capacity or not exists(select 1 from lc_private.municipal_regulation_centers where (company_id,id)=(new.company_id,new.center_id) and active) or not exists(select 1 from public.services where (company_id,id)=(new.company_id,new.service_id) and active) then raise exception 'invalid offer initial state' using errcode='23514';end if;
 if new.specialty_id is not null and not exists(select 1 from lc_private.health_specialties where (company_id,category_id,id)=(new.company_id,new.specialty_category_id,new.specialty_id) and active) then raise exception 'inactive specialty' using errcode='23514';end if;
 if new.own_branch_id is not null then
 if not exists(select 1 from lc_private.municipal_health_services s join lc_private.municipal_health_units u using(company_id,branch_id) join public.branch_services b using(company_id,branch_id,service_id) where (s.company_id,s.branch_id,s.service_id)=(new.company_id,new.own_branch_id,new.service_id) and s.enabled and u.active and b.active) then raise exception 'inactive own service' using errcode='23514';end if;
 else
 if not exists(select 1 from lc_private.municipal_provider_services s join lc_private.municipal_provider_credentials c on (c.company_id,c.id)=(s.company_id,s.credential_id) join lc_private.municipal_institutional_links l on l.id=c.link_id and l.company_id=c.company_id join public.branch_services b on (b.company_id,b.branch_id,b.service_id)=(s.partner_company_id,s.partner_branch_id,s.partner_service_id) where (s.company_id,s.credential_id,s.service_id)=(new.company_id,new.credential_id,new.service_id) and s.active and b.active and l.status='active' and lower(new.period)>=c.valid_from and (c.valid_until is null or upper(new.period)-1<=c.valid_until) and (select e.status from lc_private.municipal_provider_events e where (e.company_id,e.credential_id)=(c.company_id,c.id) order by e.recorded_at desc,e.id desc limit 1)='approved') then raise exception 'provider not approved for period or service' using errcode='23514';end if;
 end if;
 return new;
end $$;
create trigger municipal_reg_offer_guard before insert or update or delete on lc_private.municipal_regulation_offers for each row execute function lc_private.guard_municipal_reg_offer();
create table lc_private.municipal_regulation_quota_balances(
 company_id uuid not null,offer_id uuid not null,branch_id uuid not null,quantity integer not null check(quantity>=0),
 primary key(company_id,offer_id,branch_id),
 foreign key(company_id,offer_id) references lc_private.municipal_regulation_offers(company_id,id),
 foreign key(company_id,branch_id) references lc_private.municipal_health_units(company_id,branch_id)
);
create index municipal_reg_quota_branch_idx on lc_private.municipal_regulation_quota_balances(company_id,branch_id);
create function lc_private.guard_municipal_quota_balance() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='DELETE' or pg_trigger_depth()<2 then raise exception 'quota balance only via ledger' using errcode='23514';end if;
 if tg_op='UPDATE' and (new.company_id,new.offer_id,new.branch_id) is distinct from (old.company_id,old.offer_id,old.branch_id) then raise exception 'quota identity immutable' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_reg_quota_balance_guard before insert or update or delete on lc_private.municipal_regulation_quota_balances for each row execute function lc_private.guard_municipal_quota_balance();
create table lc_private.municipal_regulation_quota_movements(
 company_id uuid not null,id uuid not null default gen_random_uuid(),offer_id uuid not null,movement_key uuid not null,
 from_branch_id uuid,to_branch_id uuid,quantity integer not null check(quantity>0),actor_staff_id uuid not null,
 justification text not null check(length(btrim(justification))>0),recorded_at timestamptz not null default now(),
 primary key(company_id,id),unique(company_id,movement_key),
 check(from_branch_id is distinct from to_branch_id),
 foreign key(company_id,offer_id) references lc_private.municipal_regulation_offers(company_id,id),
 foreign key(company_id,from_branch_id) references lc_private.municipal_health_units(company_id,branch_id),
 foreign key(company_id,to_branch_id) references lc_private.municipal_health_units(company_id,branch_id),
 foreign key(company_id,actor_staff_id) references public.staff(company_id,id)
);
create index municipal_reg_quota_move_offer_idx on lc_private.municipal_regulation_quota_movements(company_id,offer_id);
create index municipal_reg_quota_move_from_idx on lc_private.municipal_regulation_quota_movements(company_id,from_branch_id);
create index municipal_reg_quota_move_to_idx on lc_private.municipal_regulation_quota_movements(company_id,to_branch_id);
create index municipal_reg_quota_move_actor_idx on lc_private.municipal_regulation_quota_movements(company_id,actor_staff_id);
create function lc_private.apply_municipal_quota_movement() returns trigger language plpgsql security invoker set search_path='' as $$
declare available integer; o lc_private.municipal_regulation_offers%rowtype;
begin
 select * into o from lc_private.municipal_regulation_offers where (company_id,id)=(new.company_id,new.offer_id) for update;
 if not found or new.recorded_at<o.recorded_at then raise exception 'invalid offer or chronology' using errcode='23514';end if;
 if not exists(select 1 from lc_private.municipal_regulation_centers c join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(c.company_id,c.branch_id,new.actor_staff_id) where (c.company_id,c.id)=(o.company_id,o.center_id) and c.active and b.active) then raise exception 'actor outside central' using errcode='23514';end if;
 if new.to_branch_id is not null and not exists(select 1 from lc_private.municipal_health_units where (company_id,branch_id)=(new.company_id,new.to_branch_id) and active) then raise exception 'inactive destination' using errcode='23514';end if;
 if new.from_branch_id is null then
 if o.unallocated<new.quantity then raise exception 'unallocated quota insufficient' using errcode='23514';end if;
 update lc_private.municipal_regulation_offers set unallocated=unallocated-new.quantity where (company_id,id)=(new.company_id,new.offer_id);
 else
 select quantity into available from lc_private.municipal_regulation_quota_balances where (company_id,offer_id,branch_id)=(new.company_id,new.offer_id,new.from_branch_id);
 if available is null or available<new.quantity then raise exception 'branch quota insufficient' using errcode='23514';end if;
 update lc_private.municipal_regulation_quota_balances set quantity=quantity-new.quantity where (company_id,offer_id,branch_id)=(new.company_id,new.offer_id,new.from_branch_id);
 end if;
 if new.to_branch_id is null then
 update lc_private.municipal_regulation_offers set unallocated=unallocated+new.quantity where (company_id,id)=(new.company_id,new.offer_id);
 else
 insert into lc_private.municipal_regulation_quota_balances(company_id,offer_id,branch_id,quantity) values(new.company_id,new.offer_id,new.to_branch_id,new.quantity) on conflict(company_id,offer_id,branch_id) do update set quantity=lc_private.municipal_regulation_quota_balances.quantity+excluded.quantity;
 end if;
 return new;
end $$;
create trigger municipal_reg_quota_apply after insert on lc_private.municipal_regulation_quota_movements for each row execute function lc_private.apply_municipal_quota_movement();
create trigger municipal_reg_quota_movement_immutable before update or delete on lc_private.municipal_regulation_quota_movements for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_regulation_offers enable row level security;
revoke all on lc_private.municipal_regulation_offers from public,anon,authenticated,service_role;
alter table lc_private.municipal_regulation_quota_balances enable row level security;
revoke all on lc_private.municipal_regulation_quota_balances from public,anon,authenticated,service_role;
alter table lc_private.municipal_regulation_quota_movements enable row level security;
revoke all on lc_private.municipal_regulation_quota_movements from public,anon,authenticated,service_role;
revoke all on function lc_private.guard_municipal_reg_offer(),lc_private.guard_municipal_quota_balance(),lc_private.apply_municipal_quota_movement() from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_acs_assignments,lc_private.municipal_ace_agents,lc_private.municipal_ace_assignments,lc_private.municipal_field_routes,lc_private.municipal_field_visits,lc_private.municipal_visit_locations,lc_private.municipal_regulation_offers,lc_private.municipal_regulation_quota_balances,lc_private.municipal_regulation_quota_movements,lc_private.municipal_regulation_demand_items,lc_private.municipal_regulation_queue_entries,lc_private.municipal_regulation_queue_withdrawals,lc_private.municipal_regulation_protocols,lc_private.municipal_regulation_protocol_versions,lc_private.municipal_regulation_priority_criteria,lc_private.municipal_regulation_classifications,lc_private.municipal_regulation_complement_requests,lc_private.municipal_regulation_complement_responses,lc_private.municipal_regulation_deadlines,lc_private.municipal_regulation_centers,lc_private.municipal_regulators,lc_private.municipal_regulation_requests,lc_private.municipal_regulation_assignments,lc_private.municipal_regulation_events,lc_private.municipal_offline_operations,lc_private.municipal_epidemiology_monthly,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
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
