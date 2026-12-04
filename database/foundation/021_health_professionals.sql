create table lc_private.health_professional_categories (
 company_id uuid not null references public.companies(id),
 id uuid not null default gen_random_uuid(),
 name text not null check(length(trim(name))>0),
 active boolean not null default true,
 primary key(company_id,id), unique(company_id,name)
);
create table lc_private.health_specialties (
 company_id uuid not null, category_id uuid not null,
 id uuid not null default gen_random_uuid(),
 name text not null check(length(trim(name))>0),
 active boolean not null default true,
 primary key(company_id,category_id,id),
 unique(company_id,category_id,name),
 foreign key(company_id,category_id) references lc_private.health_professional_categories(company_id,id)
);
create table lc_private.health_registration_authorities (
 company_id uuid not null references public.companies(id),
 id uuid not null default gen_random_uuid(),
 name text not null check(length(trim(name))>0),
 code text not null check(length(trim(code))>0),
 jurisdiction text not null check(length(trim(jurisdiction))>0),
 active boolean not null default true,
 primary key(company_id,id), unique(company_id,code,jurisdiction)
);
create table lc_private.health_staff_categories (
 company_id uuid not null, staff_id uuid not null, category_id uuid not null,
 active boolean not null default true,
 primary key(company_id,staff_id,category_id),
 foreign key(company_id,staff_id) references public.staff(company_id,id),
 foreign key(company_id,category_id) references lc_private.health_professional_categories(company_id,id)
);
create table lc_private.health_professional_registrations (
 company_id uuid not null, staff_id uuid not null, category_id uuid not null,
 id uuid not null default gen_random_uuid(), authority_id uuid not null,
 registration_number text not null check(length(trim(registration_number))>0),
 verification_status text not null default 'pending' check(verification_status in ('pending','verified','rejected','suspended','revoked')),
 verified_at timestamptz, valid_until date,
 primary key(company_id,id),
 unique(company_id,authority_id,registration_number),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 foreign key(company_id,authority_id) references lc_private.health_registration_authorities(company_id,id),
 check(verification_status<>'verified' or verified_at is not null)
);
create table lc_private.health_staff_specialties (
 company_id uuid not null, staff_id uuid not null, category_id uuid not null, specialty_id uuid not null,
 verification_status text not null default 'pending' check(verification_status in ('pending','verified','rejected','suspended','revoked')),
 verified_at timestamptz,
 primary key(company_id,staff_id,category_id,specialty_id),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 foreign key(company_id,category_id,specialty_id) references lc_private.health_specialties(company_id,category_id,id),
 check(verification_status<>'verified' or verified_at is not null)
);
create table lc_private.health_clinical_capabilities (
 company_id uuid not null, category_id uuid not null,
 id uuid not null default gen_random_uuid(), module_code text not null check(module_code in ('health_clinic','health_hospital','health_lab','health_imaging','health_pharmacy','health_vaccination')),
 name text not null check(length(trim(name))>0),
 active boolean not null default true,
 primary key(company_id,category_id,id),
 unique(company_id,category_id,module_code,name),
 unique(company_id,category_id,id,module_code),
 foreign key(company_id,category_id) references lc_private.health_professional_categories(company_id,id),
 foreign key(module_code) references public.modules(code)
);
create table lc_private.health_staff_capabilities (
 company_id uuid not null, branch_id uuid not null, staff_id uuid not null, category_id uuid not null, capability_id uuid not null, module_code text not null,
 approved_at timestamptz not null default now(), expires_at timestamptz, revoked_at timestamptz,
 id uuid not null default gen_random_uuid(),
 primary key(company_id,id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 foreign key(company_id,category_id,capability_id,module_code) references lc_private.health_clinical_capabilities(company_id,category_id,id,module_code),
 foreign key(company_id,module_code) references public.company_modules(company_id,module_code),
 check(expires_at is null or expires_at>approved_at),
 check(revoked_at is null or revoked_at>=approved_at)
);
create unique index health_staff_capabilities_open_idx on lc_private.health_staff_capabilities(company_id,branch_id,staff_id,category_id,capability_id) where revoked_at is null;
create index health_staff_categories_category_idx on lc_private.health_staff_categories(company_id,category_id);
create index health_registrations_staff_idx on lc_private.health_professional_registrations(company_id,staff_id,category_id);
create index health_staff_specialties_specialty_idx on lc_private.health_staff_specialties(company_id,category_id,specialty_id);
create index health_capabilities_module_idx on lc_private.health_clinical_capabilities(module_code);
create index health_staff_capabilities_staff_idx on lc_private.health_staff_capabilities(company_id,staff_id,category_id);
create index health_staff_capabilities_branch_idx on lc_private.health_staff_capabilities(company_id,branch_id,staff_id);
create index health_staff_capabilities_capability_idx on lc_private.health_staff_capabilities(company_id,category_id,capability_id,module_code);
create index health_staff_capabilities_module_idx on lc_private.health_staff_capabilities(company_id,module_code);
do $$ declare t text; begin
foreach t in array array['health_professional_categories','health_specialties','health_registration_authorities','health_staff_categories','health_professional_registrations','health_staff_specialties','health_clinical_capabilities','health_staff_capabilities'] loop
execute format('alter table lc_private.%I enable row level security',t);
execute format('revoke all on lc_private.%I from public,anon,authenticated,service_role',t);
end loop; end $$;
