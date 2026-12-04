insert into public.modules(code,name) values
 ('health_clinic','Saúde — Gestão clínica e profissional'),
 ('health_hospital','Saúde — Gestão hospitalar'),
 ('health_lab','Saúde — Laboratório de análises clínicas'),
 ('health_imaging','Saúde — Diagnóstico por imagem'),
 ('health_pharmacy','Saúde — Farmácia e dispensação'),
 ('health_vaccination','Saúde — Sala de vacinação');
create table lc_private.clinical_patients (
 id uuid primary key default gen_random_uuid(),
 company_id uuid not null references public.companies(id),
 customer_id uuid not null,
 patient_number text not null check(length(trim(patient_number))>0),
 created_at timestamptz not null default now(),
 active boolean not null default true,
 unique(company_id,id),
 unique(company_id,customer_id),
 unique(company_id,patient_number),
 unique(company_id,id,customer_id),
 foreign key(company_id,customer_id) references public.customers(company_id,id)
);
create table lc_private.clinical_patient_branches (
 company_id uuid not null,
 branch_id uuid not null,
 patient_id uuid not null,
 customer_id uuid not null,
 active boolean not null default true,
 primary key(company_id,branch_id,patient_id),
 foreign key(company_id,patient_id,customer_id) references lc_private.clinical_patients(company_id,id,customer_id),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id)
);
create index clinical_patient_branches_patient_idx on lc_private.clinical_patient_branches(company_id,patient_id,customer_id);
create index clinical_patient_branches_customer_idx on lc_private.clinical_patient_branches(company_id,branch_id,customer_id);
create table lc_private.clinical_records (
 id uuid primary key default gen_random_uuid(),
 company_id uuid not null,
 patient_id uuid not null,
 created_at timestamptz not null default now(),
 unique(company_id,id),
 unique(company_id,patient_id),
 foreign key(company_id,patient_id) references lc_private.clinical_patients(company_id,id)
);
create table lc_private.clinical_care_assignments (
 id uuid primary key default gen_random_uuid(),
 company_id uuid not null,
 branch_id uuid not null,
 patient_id uuid not null,
 staff_id uuid not null,
 module_code text not null check(module_code in ('health_clinic','health_hospital','health_lab','health_imaging','health_pharmacy','health_vaccination')),
 assigned_at timestamptz not null default now(),
 expires_at timestamptz,
 revoked_at timestamptz,
 foreign key(company_id,branch_id,patient_id) references lc_private.clinical_patient_branches(company_id,branch_id,patient_id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,module_code) references public.company_modules(company_id,module_code),
 check(expires_at is null or expires_at>assigned_at),
 check(revoked_at is null or revoked_at>=assigned_at)
);
create unique index clinical_care_assignments_open_idx on lc_private.clinical_care_assignments(company_id,branch_id,patient_id,staff_id,module_code) where revoked_at is null;
create index clinical_care_assignments_patient_idx on lc_private.clinical_care_assignments(company_id,branch_id,patient_id);
create index clinical_care_assignments_staff_idx on lc_private.clinical_care_assignments(company_id,branch_id,staff_id);
create index clinical_care_assignments_module_idx on lc_private.clinical_care_assignments(company_id,module_code);
alter table lc_private.clinical_patients enable row level security;
alter table lc_private.clinical_patient_branches enable row level security;
alter table lc_private.clinical_records enable row level security;
alter table lc_private.clinical_care_assignments enable row level security;
revoke all on lc_private.clinical_patients,lc_private.clinical_patient_branches,lc_private.clinical_records,lc_private.clinical_care_assignments from public,anon,authenticated,service_role;
