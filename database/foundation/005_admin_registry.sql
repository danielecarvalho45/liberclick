
create table public.customers (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 display_name text not null check(length(trim(display_name))>0), customer_code text,
 email text, phone text, active boolean not null default true, created_at timestamptz not null default now(),
 unique(company_id,id), unique(company_id,customer_code)
);
create table public.customer_branches (
 company_id uuid not null, branch_id uuid not null, customer_id uuid not null,
 active boolean not null default true,
 primary key(company_id,branch_id,customer_id),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,customer_id) references public.customers(company_id,id)
);
create index customer_branches_customer_idx on public.customer_branches(company_id,customer_id);
create table public.services (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 name text not null check(length(trim(name))>0), description text, active boolean not null default true,
 default_duration_minutes integer check(default_duration_minutes>0), created_at timestamptz not null default now(),
 unique(company_id,id), unique(company_id,name)
);
create table public.branch_services (
 company_id uuid not null, branch_id uuid not null, service_id uuid not null,
 active boolean not null default true,
 primary key(company_id,branch_id,service_id),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,service_id) references public.services(company_id,id)
);
create index branch_services_service_idx on public.branch_services(company_id,service_id);
create table public.staff (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 user_id uuid, display_name text not null check(length(trim(display_name))>0), staff_code text,
 active boolean not null default true, created_at timestamptz not null default now(),
 foreign key(company_id,user_id) references public.memberships(company_id,user_id),
 unique(company_id,id), unique(company_id,user_id), unique(company_id,staff_code)
);
create table public.staff_branches (
 company_id uuid not null, branch_id uuid not null, staff_id uuid not null, department_id uuid,
 active boolean not null default true,
 primary key(company_id,branch_id,staff_id),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,staff_id) references public.staff(company_id,id),
 foreign key(company_id,branch_id,department_id) references public.departments(company_id,branch_id,id)
);
create index staff_branches_staff_idx on public.staff_branches(company_id,staff_id);
create index staff_branches_department_idx on public.staff_branches(company_id,branch_id,department_id);
create table public.staff_services (
 company_id uuid not null, branch_id uuid not null, staff_id uuid not null, service_id uuid not null,
 active boolean not null default true,
 primary key(company_id,branch_id,staff_id,service_id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,branch_id,service_id) references public.branch_services(company_id,branch_id,service_id)
);
create index staff_services_service_idx on public.staff_services(company_id,branch_id,service_id);
create table public.operational_resources (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, department_id uuid,
 name text not null check(length(trim(name))>0), resource_type text not null check(length(trim(resource_type))>0),
 active boolean not null default true, created_at timestamptz not null default now(),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,branch_id,department_id) references public.departments(company_id,branch_id,id),
 unique(company_id,branch_id,id), unique(company_id,branch_id,name)
);
create index operational_resources_department_idx on public.operational_resources(company_id,branch_id,department_id);
alter table public.customers enable row level security;
revoke all on public.customers from public,anon,authenticated;
grant select on public.customers to authenticated;
alter table public.customer_branches enable row level security;
revoke all on public.customer_branches from public,anon,authenticated;
grant select on public.customer_branches to authenticated;
alter table public.services enable row level security;
revoke all on public.services from public,anon,authenticated;
grant select on public.services to authenticated;
alter table public.branch_services enable row level security;
revoke all on public.branch_services from public,anon,authenticated;
grant select on public.branch_services to authenticated;
alter table public.staff enable row level security;
revoke all on public.staff from public,anon,authenticated;
grant select on public.staff to authenticated;
alter table public.staff_branches enable row level security;
revoke all on public.staff_branches from public,anon,authenticated;
grant select on public.staff_branches to authenticated;
alter table public.staff_services enable row level security;
revoke all on public.staff_services from public,anon,authenticated;
grant select on public.staff_services to authenticated;
alter table public.operational_resources enable row level security;
revoke all on public.operational_resources from public,anon,authenticated;
grant select on public.operational_resources to authenticated;
create policy admin_branch_read on public.customer_branches for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
create policy admin_branch_read on public.branch_services for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
create policy admin_branch_read on public.staff_branches for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
create policy admin_branch_read on public.staff_services for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
create policy admin_branch_read on public.operational_resources for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
create policy admin_customer_read on public.customers for select to authenticated using(exists(select 1 from public.customer_branches b where b.company_id=customers.company_id and b.customer_id=customers.id and b.active));
create policy admin_service_read on public.services for select to authenticated using(exists(select 1 from public.branch_services b where b.company_id=services.company_id and b.service_id=services.id and b.active));
create policy admin_staff_read on public.staff for select to authenticated using(exists(select 1 from public.staff_branches b where b.company_id=staff.company_id and b.staff_id=staff.id and b.active));
