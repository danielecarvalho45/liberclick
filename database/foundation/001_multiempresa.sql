
create table public.companies (
 id uuid primary key default gen_random_uuid(), name text not null check(length(trim(name))>0),
 active boolean not null default true, created_at timestamptz not null default now()
);
create table public.branches (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 name text not null, active boolean not null default true, unique(company_id,id), unique(company_id,name)
);
create table public.departments (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null,
 name text not null, active boolean not null default true,
 foreign key(company_id,branch_id) references public.branches(company_id,id), unique(company_id,branch_id,id), unique(company_id,branch_id,name)
);
create table public.profiles (
 user_id uuid primary key references auth.users(id) on delete cascade,
 display_name text not null, created_at timestamptz not null default now()
);
create table public.roles (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 name text not null, active boolean not null default true, unique(company_id,id), unique(company_id,name)
);
create table public.permissions (
 code text primary key, description text not null
);
create table public.role_permissions (
 company_id uuid not null, role_id uuid not null, permission_code text not null references public.permissions(code),
 primary key(company_id,role_id,permission_code),
 foreign key(company_id,role_id) references public.roles(company_id,id)
);
create table public.memberships (
 company_id uuid not null references public.companies(id), user_id uuid not null references public.profiles(user_id),
 role_id uuid not null, active boolean not null default true, all_branches boolean not null default false,
 primary key(company_id,user_id), foreign key(company_id,role_id) references public.roles(company_id,id)
);
create table public.branch_memberships (
 company_id uuid not null, branch_id uuid not null, user_id uuid not null,
 primary key(company_id,branch_id,user_id),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,user_id) references public.memberships(company_id,user_id)
);
create table public.modules (
 code text primary key, name text not null
);
create table public.company_modules (
 company_id uuid not null references public.companies(id), module_code text not null references public.modules(code),
 enabled boolean not null default false, primary key(company_id,module_code)
);
create table public.company_branding (
 company_id uuid primary key references public.companies(id),
 display_name text not null, primary_color text check(primary_color ~ '^#[0-9A-Fa-f]{6}$'), logo_path text
);
create table public.audit_events (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 actor_id uuid references auth.users(id) on delete set null, action text not null, entity_type text not null,
 entity_id uuid, occurred_at timestamptz not null default now()
);
create index memberships_user_idx on public.memberships(user_id,company_id);
create index branch_memberships_user_idx on public.branch_memberships(user_id,company_id,branch_id);
create index audit_events_company_time_idx on public.audit_events(company_id,occurred_at);
create index memberships_role_idx on public.memberships(company_id,role_id);
create index company_modules_module_idx on public.company_modules(module_code);
create index role_permissions_permission_idx on public.role_permissions(permission_code);
create index audit_events_actor_idx on public.audit_events(actor_id);
insert into public.modules(code,name) values ('admin','Administrativo'),('finance','Financeiro'),('pos','PDV'),('hr','RH'),('logistics','Logística');
-- Foundation is deny-by-default. Only own membership/profile and authorized unit metadata are readable.
alter table public.companies enable row level security;
revoke all on public.companies from public, anon, authenticated;
alter table public.branches enable row level security;
revoke all on public.branches from public, anon, authenticated;
alter table public.departments enable row level security;
revoke all on public.departments from public, anon, authenticated;
alter table public.profiles enable row level security;
revoke all on public.profiles from public, anon, authenticated;
alter table public.roles enable row level security;
revoke all on public.roles from public, anon, authenticated;
alter table public.permissions enable row level security;
revoke all on public.permissions from public, anon, authenticated;
alter table public.role_permissions enable row level security;
revoke all on public.role_permissions from public, anon, authenticated;
alter table public.memberships enable row level security;
revoke all on public.memberships from public, anon, authenticated;
alter table public.branch_memberships enable row level security;
revoke all on public.branch_memberships from public, anon, authenticated;
alter table public.modules enable row level security;
revoke all on public.modules from public, anon, authenticated;
alter table public.company_modules enable row level security;
revoke all on public.company_modules from public, anon, authenticated;
alter table public.company_branding enable row level security;
revoke all on public.company_branding from public, anon, authenticated;
alter table public.audit_events enable row level security;
revoke all on public.audit_events from public, anon, authenticated;
grant select on public.profiles,public.memberships,public.branch_memberships,public.companies,public.branches,public.departments,public.company_modules,public.company_branding to authenticated;
create policy own_profile on public.profiles for select to authenticated using (user_id=(select auth.uid()));
create policy own_memberships on public.memberships for select to authenticated using (user_id=(select auth.uid()) and active);
create policy own_branch_memberships on public.branch_memberships for select to authenticated using (user_id=(select auth.uid()) and exists(select 1 from public.memberships m where m.company_id=branch_memberships.company_id and m.user_id=(select auth.uid()) and m.active));
create policy member_company on public.companies for select to authenticated using (active and exists(select 1 from public.memberships m where m.company_id=companies.id and m.user_id=(select auth.uid()) and m.active));
create policy member_branch on public.branches for select to authenticated using (active and exists(select 1 from public.companies c where c.id=branches.company_id) and exists(select 1 from public.memberships m where m.company_id=branches.company_id and m.user_id=(select auth.uid()) and m.active and (m.all_branches or exists(select 1 from public.branch_memberships b where b.company_id=branches.company_id and b.branch_id=branches.id and b.user_id=m.user_id))));
create policy member_department on public.departments for select to authenticated using (active and exists(select 1 from public.branches b where b.company_id=departments.company_id and b.id=departments.branch_id));
create policy member_modules on public.company_modules for select to authenticated using (enabled and exists(select 1 from public.companies c where c.id=company_modules.company_id));
create policy member_branding on public.company_branding for select to authenticated using (exists(select 1 from public.companies c where c.id=company_branding.company_id));
