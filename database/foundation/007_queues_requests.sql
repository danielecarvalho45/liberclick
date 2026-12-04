
create table public.service_queues (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, service_id uuid,
 name text not null check(length(trim(name))>0), queue_type text not null check(queue_type in ('waiting','offer','no_response','recovery','no_show','custom')),
 active boolean not null default true, created_at timestamptz not null default now(),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,branch_id,service_id) references public.branch_services(company_id,branch_id,service_id),
 unique(company_id,branch_id,id)
);
create index service_queues_service_idx on public.service_queues(company_id,branch_id,service_id);
create table public.queue_entries (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, queue_id uuid not null, customer_id uuid not null,
 status text not null default 'waiting' check(status in ('waiting','in_progress','resolved','cancelled','transferred')),
 priority integer not null default 0 check(priority>=0), entered_at timestamptz not null default now(), next_action_at timestamptz, closed_at timestamptz check(closed_at>=entered_at),
 foreign key(company_id,branch_id,queue_id) references public.service_queues(company_id,branch_id,id),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 unique(company_id,branch_id,id), unique(company_id,branch_id,id,customer_id)
);
create index queue_entries_queue_idx on public.queue_entries(company_id,branch_id,queue_id,status,next_action_at);
create index queue_entries_customer_idx on public.queue_entries(company_id,branch_id,customer_id);
create table public.queue_events (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, entry_id uuid not null,
 actor_id uuid, event_code text not null, occurred_at timestamptz not null default now(), reason text,
 foreign key(company_id,branch_id,entry_id) references public.queue_entries(company_id,branch_id,id),
 foreign key(company_id,actor_id) references public.memberships(company_id,user_id)
);
create index queue_events_entry_idx on public.queue_events(company_id,branch_id,entry_id,occurred_at);
create table public.service_offers (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, customer_id uuid not null,
 entry_id uuid, service_id uuid not null, appointment_id uuid,
 status text not null default 'pending' check(status in ('pending','accepted','declined','no_response','expired','cancelled')),
 offered_at timestamptz not null default now(), expires_at timestamptz check(expires_at>=offered_at),
 responded_at timestamptz check(responded_at>=offered_at),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 foreign key(company_id,branch_id,entry_id,customer_id) references public.queue_entries(company_id,branch_id,id,customer_id),
 foreign key(company_id,branch_id,service_id) references public.branch_services(company_id,branch_id,service_id),
 foreign key(company_id,branch_id,appointment_id,customer_id) references public.appointment_participants(company_id,branch_id,appointment_id,customer_id),
 unique(company_id,branch_id,id)
);
create index service_offers_customer_idx on public.service_offers(company_id,branch_id,customer_id);
create index service_offers_entry_idx on public.service_offers(company_id,branch_id,entry_id);
create table public.no_show_cases (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, appointment_id uuid not null, customer_id uuid not null,
 reported_by uuid, status text not null default 'open' check(status in ('open','in_progress','resolved','closed')),
 reported_at timestamptz not null default now(), resolved_at timestamptz check(resolved_at>=reported_at),
 foreign key(company_id,branch_id,appointment_id,customer_id) references public.appointment_participants(company_id,branch_id,appointment_id,customer_id),
 foreign key(company_id,reported_by) references public.memberships(company_id,user_id),
 unique(company_id,branch_id,appointment_id,customer_id)
);
create table public.internal_requests (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, customer_id uuid,
 requested_by uuid not null, assigned_to uuid, request_type text not null, subject text not null check(length(trim(subject))>0),
 status text not null default 'open' check(status in ('open','accepted','in_progress','resolved','cancelled')),
 created_at timestamptz not null default now(), resolved_at timestamptz check(resolved_at>=created_at),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 foreign key(company_id,requested_by) references public.memberships(company_id,user_id),
 foreign key(company_id,assigned_to) references public.memberships(company_id,user_id),
 unique(company_id,branch_id,id)
);
create index internal_requests_branch_idx on public.internal_requests(company_id,branch_id,status,created_at);
create table public.request_events (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, request_id uuid not null,
 actor_id uuid, event_code text not null, occurred_at timestamptz not null default now(), reason text,
 foreign key(company_id,branch_id,request_id) references public.internal_requests(company_id,branch_id,id),
 foreign key(company_id,actor_id) references public.memberships(company_id,user_id)
);
create index request_events_request_idx on public.request_events(company_id,branch_id,request_id,occurred_at);
create table public.service_referrals (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, customer_id uuid not null,
 request_id uuid, target_service_id uuid, target_description text,
 status text not null default 'open' check(status in ('open','in_progress','completed','cancelled')),
 created_at timestamptz not null default now(),
 check(target_service_id is not null or length(trim(coalesce(target_description,'')))>0),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 foreign key(company_id,branch_id,request_id) references public.internal_requests(company_id,branch_id,id),
 foreign key(company_id,branch_id,target_service_id) references public.branch_services(company_id,branch_id,service_id)
);
create index service_referrals_customer_idx on public.service_referrals(company_id,branch_id,customer_id);
create table public.notifications (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, recipient_id uuid not null,
 request_id uuid, event_code text not null, title text not null, message text,
 created_at timestamptz not null default now(), read_at timestamptz check(read_at>=created_at), resolved_at timestamptz check(resolved_at>=created_at),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,recipient_id) references public.memberships(company_id,user_id),
 foreign key(company_id,branch_id,request_id) references public.internal_requests(company_id,branch_id,id)
);
create index notifications_recipient_idx on public.notifications(recipient_id,company_id,branch_id,created_at);
alter table public.service_queues enable row level security;
revoke all on public.service_queues from public,anon,authenticated;
grant select on public.service_queues to authenticated;
create policy admin_branch_read on public.service_queues for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.queue_entries enable row level security;
revoke all on public.queue_entries from public,anon,authenticated;
grant select on public.queue_entries to authenticated;
create policy admin_branch_read on public.queue_entries for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.queue_events enable row level security;
revoke all on public.queue_events from public,anon,authenticated;
grant select on public.queue_events to authenticated;
create policy admin_branch_read on public.queue_events for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.service_offers enable row level security;
revoke all on public.service_offers from public,anon,authenticated;
grant select on public.service_offers to authenticated;
create policy admin_branch_read on public.service_offers for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.no_show_cases enable row level security;
revoke all on public.no_show_cases from public,anon,authenticated;
grant select on public.no_show_cases to authenticated;
create policy admin_branch_read on public.no_show_cases for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.internal_requests enable row level security;
revoke all on public.internal_requests from public,anon,authenticated;
grant select on public.internal_requests to authenticated;
create policy admin_branch_read on public.internal_requests for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.request_events enable row level security;
revoke all on public.request_events from public,anon,authenticated;
grant select on public.request_events to authenticated;
create policy admin_branch_read on public.request_events for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.service_referrals enable row level security;
revoke all on public.service_referrals from public,anon,authenticated;
grant select on public.service_referrals to authenticated;
create policy admin_branch_read on public.service_referrals for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.notifications enable row level security;
revoke all on public.notifications from public,anon,authenticated;
grant select on public.notifications to authenticated;
create policy admin_branch_read on public.notifications for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id) and recipient_id=(select auth.uid()));
