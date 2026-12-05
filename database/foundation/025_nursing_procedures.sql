create table lc_private.care_contexts (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, encounter_id uuid, admission_id uuid,
 unique(company_id,branch_id,patient_id,id), unique(encounter_id), unique(admission_id),
 foreign key(company_id,branch_id,patient_id,encounter_id) references lc_private.clinical_encounters(company_id,branch_id,patient_id,id),
 foreign key(company_id,branch_id,patient_id,admission_id) references lc_private.hospital_admissions(company_id,branch_id,patient_id,id),
 check(num_nonnulls(encounter_id,admission_id)=1)
);
create table lc_private.care_vital_observations (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, context_id uuid not null, staff_id uuid not null, category_id uuid not null, metric_code text not null check(length(trim(metric_code))>0), measured_value numeric not null check(measured_value not in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)), unit_code text not null check(length(trim(unit_code))>0), observed_at timestamptz not null, recorded_at timestamptz not null default now(),
 foreign key(company_id,branch_id,patient_id,context_id) references lc_private.care_contexts(company_id,branch_id,patient_id,id), foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id), foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id), check(observed_at<=recorded_at)
);
create table lc_private.care_progress_entries (
 entry_id uuid primary key, company_id uuid not null, branch_id uuid not null, patient_id uuid not null, context_id uuid not null, staff_id uuid not null, category_id uuid not null,
 foreign key(company_id,branch_id,patient_id,context_id) references lc_private.care_contexts(company_id,branch_id,patient_id,id), foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id), foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id), foreign key(company_id,branch_id,patient_id,staff_id,category_id,entry_id) references lc_private.clinical_record_entries(company_id,branch_id,patient_id,author_staff_id,category_id,id)
);
create table lc_private.care_procedure_catalog (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id), code text not null check(length(trim(code))>0), name text not null check(length(trim(name))>0), active boolean not null default true, unique(company_id,id), unique(company_id,code)
);
create table lc_private.care_orders (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, context_id uuid not null, staff_id uuid not null, category_id uuid not null, procedure_id uuid not null, instructions text not null check(length(trim(instructions))>0), ordered_at timestamptz not null default now(), status text not null default 'planned' check(status in ('planned','active','completed','cancelled')),
 unique(company_id,branch_id,patient_id,context_id,id), foreign key(company_id,branch_id,patient_id,context_id) references lc_private.care_contexts(company_id,branch_id,patient_id,id), foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id), foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id), foreign key(company_id,procedure_id) references lc_private.care_procedure_catalog(company_id,id)
);
create table lc_private.care_executions (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, context_id uuid not null, staff_id uuid not null, category_id uuid not null, order_id uuid not null, performed_at timestamptz not null, outcome text not null check(outcome in ('performed','partial','not_performed')), notes text, recorded_at timestamptz not null default now(),
 unique(company_id,branch_id,patient_id,context_id,id), foreign key(company_id,branch_id,patient_id,context_id) references lc_private.care_contexts(company_id,branch_id,patient_id,id), foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id), foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id), foreign key(company_id,branch_id,patient_id,context_id,order_id) references lc_private.care_orders(company_id,branch_id,patient_id,context_id,id), check(performed_at<=recorded_at), check(outcome='performed' or nullif(trim(notes),'') is not null)
);
create table lc_private.care_execution_events (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, context_id uuid not null, staff_id uuid not null, category_id uuid not null, execution_id uuid not null, event_type text not null check(event_type in ('reviewed','correction_requested','acknowledged')), event_at timestamptz not null default now(), notes text,
 foreign key(company_id,branch_id,patient_id,context_id) references lc_private.care_contexts(company_id,branch_id,patient_id,id), foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id), foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id), foreign key(company_id,branch_id,patient_id,context_id,execution_id) references lc_private.care_executions(company_id,branch_id,patient_id,context_id,id)
);
alter table lc_private.care_contexts enable row level security;
revoke all on lc_private.care_contexts from public,anon,authenticated,service_role;
alter table lc_private.care_vital_observations enable row level security;
revoke all on lc_private.care_vital_observations from public,anon,authenticated,service_role;
alter table lc_private.care_progress_entries enable row level security;
revoke all on lc_private.care_progress_entries from public,anon,authenticated,service_role;
alter table lc_private.care_procedure_catalog enable row level security;
revoke all on lc_private.care_procedure_catalog from public,anon,authenticated,service_role;
alter table lc_private.care_orders enable row level security;
revoke all on lc_private.care_orders from public,anon,authenticated,service_role;
alter table lc_private.care_executions enable row level security;
revoke all on lc_private.care_executions from public,anon,authenticated,service_role;
alter table lc_private.care_execution_events enable row level security;
revoke all on lc_private.care_execution_events from public,anon,authenticated,service_role;
create index care_vital_observations_context_idx on lc_private.care_vital_observations(company_id,branch_id,patient_id,context_id);
create index care_vital_observations_staff_idx on lc_private.care_vital_observations(company_id,staff_id,category_id);
create index care_progress_entries_context_idx on lc_private.care_progress_entries(company_id,branch_id,patient_id,context_id);
create index care_progress_entries_staff_idx on lc_private.care_progress_entries(company_id,staff_id,category_id);
create index care_orders_context_idx on lc_private.care_orders(company_id,branch_id,patient_id,context_id);
create index care_orders_staff_idx on lc_private.care_orders(company_id,staff_id,category_id);
create index care_executions_context_idx on lc_private.care_executions(company_id,branch_id,patient_id,context_id);
create index care_executions_staff_idx on lc_private.care_executions(company_id,staff_id,category_id);
create index care_execution_events_context_idx on lc_private.care_execution_events(company_id,branch_id,patient_id,context_id);
create index care_execution_events_staff_idx on lc_private.care_execution_events(company_id,staff_id,category_id);
create index care_executions_order_idx on lc_private.care_executions(company_id,branch_id,patient_id,context_id,order_id);
create index care_execution_events_execution_idx on lc_private.care_execution_events(company_id,branch_id,patient_id,context_id,execution_id);
