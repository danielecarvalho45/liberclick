
alter table public.audit_events add constraint audit_events_company_identity unique(company_id,id);
grant select on public.audit_events to authenticated;
create policy company_audit_read on public.audit_events for select to authenticated using(lc_private.has_permission(company_id,'audit.read'));
create table public.audit_change_fields (
 company_id uuid not null, audit_event_id uuid not null, field_name text not null check(length(trim(field_name))>0),
 primary key(company_id,audit_event_id,field_name),
 foreign key(company_id,audit_event_id) references public.audit_events(company_id,id)
);
create table public.platform_access_events (
 id uuid primary key default gen_random_uuid(), company_id uuid references public.companies(id), branch_id uuid,
 actor_id uuid references auth.users(id) on delete set null,
 event_code text not null check(length(trim(event_code))>0),
 outcome text not null check(outcome in ('allowed','denied','error','unknown')),
 occurred_at timestamptz not null default now(),
 check(branch_id is null or company_id is not null),
 foreign key(company_id,branch_id) references public.branches(company_id,id)
);
create index platform_access_events_time_idx on public.platform_access_events(occurred_at);
create index platform_access_events_company_idx on public.platform_access_events(company_id,branch_id,occurred_at);
create index platform_access_events_actor_idx on public.platform_access_events(actor_id);
create table public.security_incidents (
 id uuid primary key default gen_random_uuid(), company_id uuid references public.companies(id), branch_id uuid,
 category text not null, severity text not null check(severity in ('low','medium','high','critical')),
 status text not null default 'open' check(status in ('open','investigating','contained','resolved','closed')),
 summary text not null, detected_at timestamptz not null default now(), resolved_at timestamptz check(resolved_at>=detected_at),
 check(branch_id is null or company_id is not null),
 foreign key(company_id,branch_id) references public.branches(company_id,id)
);
create index security_incidents_company_idx on public.security_incidents(company_id,branch_id,status);
create table public.security_incident_events (
 id uuid primary key default gen_random_uuid(), incident_id uuid not null references public.security_incidents(id),
 actor_id uuid references auth.users(id) on delete set null, event_code text not null, note text,
 occurred_at timestamptz not null default now()
);
create index security_incident_events_idx on public.security_incident_events(incident_id,occurred_at);
create index security_incident_events_actor_idx on public.security_incident_events(actor_id);
create table public.integrity_check_catalog (
 code text primary key, name text not null, active boolean not null default true
);
create table public.integrity_check_results (
 id uuid primary key default gen_random_uuid(), check_code text not null references public.integrity_check_catalog(code),
 company_id uuid references public.companies(id),
 result text not null check(result in ('passed','failed','blocked','unknown')),
 summary text, checked_at timestamptz not null default now()
);
create index integrity_check_results_idx on public.integrity_check_results(check_code,checked_at desc);
create index integrity_check_results_company_idx on public.integrity_check_results(company_id);
alter table public.audit_change_fields enable row level security;
revoke all on public.audit_change_fields from public,anon,authenticated;
grant select on public.audit_change_fields to authenticated;
create policy company_audit_read on public.audit_change_fields for select to authenticated using(lc_private.has_permission(company_id,'audit.read'));
alter table public.platform_access_events enable row level security;
revoke all on public.platform_access_events from public,anon,authenticated;
grant select on public.platform_access_events to authenticated;
create policy owner_read on public.platform_access_events for select to authenticated using((select lc_private.is_platform_owner()));
alter table public.security_incidents enable row level security;
revoke all on public.security_incidents from public,anon,authenticated;
grant select on public.security_incidents to authenticated;
create policy owner_read on public.security_incidents for select to authenticated using((select lc_private.is_platform_owner()));
alter table public.security_incident_events enable row level security;
revoke all on public.security_incident_events from public,anon,authenticated;
grant select on public.security_incident_events to authenticated;
create policy owner_read on public.security_incident_events for select to authenticated using((select lc_private.is_platform_owner()));
alter table public.integrity_check_catalog enable row level security;
revoke all on public.integrity_check_catalog from public,anon,authenticated;
grant select on public.integrity_check_catalog to authenticated;
create policy owner_read on public.integrity_check_catalog for select to authenticated using((select lc_private.is_platform_owner()));
alter table public.integrity_check_results enable row level security;
revoke all on public.integrity_check_results from public,anon,authenticated;
grant select on public.integrity_check_results to authenticated;
create policy owner_read on public.integrity_check_results for select to authenticated using((select lc_private.is_platform_owner()));
insert into public.integrity_check_catalog(code,name) values ('tenant_isolation','Isolamento empresarial'),('rls_coverage','Cobertura RLS'),('access_privileges','Privilégios de acesso'),('referential_integrity','Integridade referencial');
