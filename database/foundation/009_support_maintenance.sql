
create table public.support_tickets (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id), branch_id uuid,
 requested_by uuid not null, module_code text references public.modules(code),
 subject text not null check(length(trim(subject))>0), description text not null,
 priority text not null default 'normal' check(priority in ('low','normal','high','critical')),
 status text not null default 'open' check(status in ('open','triage','investigating','awaiting_green','authorized','in_progress','testing','validation','closed','cancelled')),
 created_at timestamptz not null default now(),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,requested_by) references public.memberships(company_id,user_id),
 unique(company_id,id)
);
create index support_tickets_company_idx on public.support_tickets(company_id,branch_id,status);
create index support_tickets_requester_idx on public.support_tickets(company_id,requested_by);
create table public.support_ticket_events (
 id uuid primary key default gen_random_uuid(), ticket_id uuid not null references public.support_tickets(id),
 actor_id uuid references auth.users(id) on delete set null, event_code text not null, note text,
 occurred_at timestamptz not null default now()
);
create index support_ticket_events_idx on public.support_ticket_events(ticket_id,occurred_at);
create table public.maintenance_diagnostics (
 id uuid primary key default gen_random_uuid(), ticket_id uuid not null references public.support_tickets(id),
 revision integer not null check(revision>0), diagnosis text not null, proposed_scope text not null,
 risk_level text not null check(risk_level in ('low','medium','high','critical')),
 test_plan text not null, created_by uuid references public.platform_memberships(user_id),
 created_at timestamptz not null default now(), unique(ticket_id,id), unique(ticket_id,revision)
);
create table public.maintenance_authorizations (
 id uuid primary key default gen_random_uuid(), ticket_id uuid not null, diagnostic_id uuid not null,
 decided_by uuid not null references public.platform_memberships(user_id),
 decision text not null check(decision in ('green','returned','cancelled')),
 decided_at timestamptz not null default now(), note text,
 foreign key(ticket_id,diagnostic_id) references public.maintenance_diagnostics(ticket_id,id),
 unique(ticket_id,diagnostic_id,id,decision)
);
create index maintenance_authorizations_diagnostic_idx on public.maintenance_authorizations(ticket_id,diagnostic_id);
create table public.maintenance_executions (
 id uuid primary key default gen_random_uuid(), ticket_id uuid not null, diagnostic_id uuid not null, authorization_id uuid not null,
 authorization_decision text not null default 'green' check(authorization_decision='green'),
 executed_by uuid references public.platform_memberships(user_id),
 status text not null default 'planned' check(status in ('planned','in_progress','completed','failed','cancelled')),
 change_reference text, started_at timestamptz, ended_at timestamptz,
 check(ended_at is null or (started_at is not null and ended_at>=started_at)),
 foreign key(ticket_id,diagnostic_id,authorization_id,authorization_decision) references public.maintenance_authorizations(ticket_id,diagnostic_id,id,decision),
 unique(ticket_id,id)
);
create index maintenance_executions_auth_idx on public.maintenance_executions(ticket_id,diagnostic_id,authorization_id);
create table public.maintenance_test_results (
 id uuid primary key default gen_random_uuid(), ticket_id uuid not null, execution_id uuid not null,
 test_type text not null check(test_type in ('technical','regression','operational')),
 result text not null check(result in ('passed','failed','blocked')),
 summary text not null, tested_by uuid references public.platform_memberships(user_id),
 tested_at timestamptz not null default now(),
 foreign key(ticket_id,execution_id) references public.maintenance_executions(ticket_id,id),
 unique(ticket_id,execution_id,id)
);
create index maintenance_test_results_execution_idx on public.maintenance_test_results(ticket_id,execution_id);
create table public.maintenance_validations (
 id uuid primary key default gen_random_uuid(), ticket_id uuid not null, execution_id uuid not null, test_result_id uuid not null,
 decided_by uuid not null references public.platform_memberships(user_id),
 decision text not null check(decision in ('approved','rejected','returned')),
 decided_at timestamptz not null default now(), note text,
 foreign key(ticket_id,execution_id,test_result_id) references public.maintenance_test_results(ticket_id,execution_id,id)
);
create index maintenance_validations_test_idx on public.maintenance_validations(ticket_id,execution_id,test_result_id);
alter table public.support_tickets enable row level security;
revoke all on public.support_tickets from public,anon,authenticated;
grant select on public.support_tickets to authenticated;
create policy owner_read on public.support_tickets for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.support_ticket_events enable row level security;
revoke all on public.support_ticket_events from public,anon,authenticated;
grant select on public.support_ticket_events to authenticated;
create policy owner_read on public.support_ticket_events for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.maintenance_diagnostics enable row level security;
revoke all on public.maintenance_diagnostics from public,anon,authenticated;
grant select on public.maintenance_diagnostics to authenticated;
create policy owner_read on public.maintenance_diagnostics for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.maintenance_authorizations enable row level security;
revoke all on public.maintenance_authorizations from public,anon,authenticated;
grant select on public.maintenance_authorizations to authenticated;
create policy owner_read on public.maintenance_authorizations for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.maintenance_executions enable row level security;
revoke all on public.maintenance_executions from public,anon,authenticated;
grant select on public.maintenance_executions to authenticated;
create policy owner_read on public.maintenance_executions for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.maintenance_test_results enable row level security;
revoke all on public.maintenance_test_results from public,anon,authenticated;
grant select on public.maintenance_test_results to authenticated;
create policy owner_read on public.maintenance_test_results for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.maintenance_validations enable row level security;
revoke all on public.maintenance_validations from public,anon,authenticated;
grant select on public.maintenance_validations to authenticated;
create policy owner_read on public.maintenance_validations for select to authenticated using ((select lc_private.is_platform_owner()));
create policy requester_read on public.support_tickets for select to authenticated using(requested_by=(select auth.uid()) and lc_private.member_company(company_id) and (branch_id is null or lc_private.member_branch(company_id,branch_id)));
