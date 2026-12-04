
create table public.communication_channels (
 company_id uuid not null, branch_id uuid not null, channel text not null check(channel in ('whatsapp','email')),
 enabled boolean not null default false, sender_label text,
 primary key(company_id,branch_id,channel),
 foreign key(company_id,branch_id) references public.branches(company_id,id)
);
create table public.message_templates (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null,
 channel text not null, template_code text not null, version integer not null default 1 check(version>0),
 subject text, body text not null check(length(trim(body))>0), active boolean not null default true,
 created_at timestamptz not null default now(),
 foreign key(company_id,branch_id,channel) references public.communication_channels(company_id,branch_id,channel),
 unique(company_id,branch_id,id,channel), unique(company_id,branch_id,channel,template_code,version)
);
create table public.customer_contact_preferences (
 company_id uuid not null, branch_id uuid not null, customer_id uuid not null, channel text not null,
 preference text not null default 'unknown' check(preference in ('unknown','allowed','declined')),
 recorded_at timestamptz not null default now(), source text,
 primary key(company_id,branch_id,customer_id,channel),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 foreign key(company_id,branch_id,channel) references public.communication_channels(company_id,branch_id,channel)
);
create table public.communications (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, customer_id uuid not null,
 channel text not null, template_id uuid, appointment_id uuid, created_by uuid,
 status text not null default 'draft' check(status in ('draft','queued','manual_opened','submitted','delivered','failed','cancelled')),
 purpose text not null, created_at timestamptz not null default now(),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 foreign key(company_id,branch_id,channel) references public.communication_channels(company_id,branch_id,channel),
 foreign key(company_id,branch_id,template_id,channel) references public.message_templates(company_id,branch_id,id,channel),
 foreign key(company_id,branch_id,appointment_id,customer_id) references public.appointment_participants(company_id,branch_id,appointment_id,customer_id),
 foreign key(company_id,created_by) references public.memberships(company_id,user_id),
 unique(company_id,branch_id,id)
);
create index communications_customer_idx on public.communications(company_id,branch_id,customer_id,created_at);
create table public.communication_attempts (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, communication_id uuid not null,
 attempt_number integer not null check(attempt_number>0), status text not null check(status in ('manual_opened','submitted','delivered','failed','unknown')),
 occurred_at timestamptz not null default now(), provider_reference text,
 foreign key(company_id,branch_id,communication_id) references public.communications(company_id,branch_id,id),
 unique(company_id,branch_id,communication_id,attempt_number)
);
create table public.confirmation_links (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, customer_id uuid not null,
 appointment_id uuid, offer_id uuid, purpose text not null check(purpose in ('appointment_confirmation','offer_response')),
 created_at timestamptz not null default now(), expires_at timestamptz not null check(expires_at>created_at),
 revoked_at timestamptz check(revoked_at>=created_at), consumed_at timestamptz check(consumed_at>=created_at and consumed_at<=expires_at),
 check((purpose='appointment_confirmation' and appointment_id is not null and offer_id is null) or (purpose='offer_response' and offer_id is not null and appointment_id is null)),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 foreign key(company_id,branch_id,appointment_id,customer_id) references public.appointment_participants(company_id,branch_id,appointment_id,customer_id),
 unique(company_id,branch_id,id)
);
alter table public.service_offers add constraint service_offers_customer_identity unique(company_id,branch_id,id,customer_id);
alter table public.confirmation_links add constraint confirmation_offer_customer_fk foreign key(company_id,branch_id,offer_id,customer_id) references public.service_offers(company_id,branch_id,id,customer_id);
create table lc_private.confirmation_link_secrets (
 link_id uuid primary key references public.confirmation_links(id),
 token_hash bytea not null unique check(octet_length(token_hash)=32)
);
alter table lc_private.confirmation_link_secrets enable row level security;
revoke all on lc_private.confirmation_link_secrets from public,anon,authenticated;
create table public.confirmation_responses (
 company_id uuid not null, branch_id uuid not null, link_id uuid not null,
 response text not null check(response in ('confirm','reschedule','decline','accept')),
 received_at timestamptz not null default now(),
 primary key(company_id,branch_id,link_id),
 foreign key(company_id,branch_id,link_id) references public.confirmation_links(company_id,branch_id,id)
);
alter table public.communication_channels enable row level security;
revoke all on public.communication_channels from public,anon,authenticated;
grant select on public.communication_channels to authenticated;
create policy admin_branch_read on public.communication_channels for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.message_templates enable row level security;
revoke all on public.message_templates from public,anon,authenticated;
grant select on public.message_templates to authenticated;
create policy admin_branch_read on public.message_templates for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.customer_contact_preferences enable row level security;
revoke all on public.customer_contact_preferences from public,anon,authenticated;
grant select on public.customer_contact_preferences to authenticated;
create policy admin_branch_read on public.customer_contact_preferences for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.communications enable row level security;
revoke all on public.communications from public,anon,authenticated;
grant select on public.communications to authenticated;
create policy admin_branch_read on public.communications for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.communication_attempts enable row level security;
revoke all on public.communication_attempts from public,anon,authenticated;
grant select on public.communication_attempts to authenticated;
create policy admin_branch_read on public.communication_attempts for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.confirmation_links enable row level security;
revoke all on public.confirmation_links from public,anon,authenticated;
grant select on public.confirmation_links to authenticated;
create policy admin_branch_read on public.confirmation_links for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.confirmation_responses enable row level security;
revoke all on public.confirmation_responses from public,anon,authenticated;
grant select on public.confirmation_responses to authenticated;
create policy admin_branch_read on public.confirmation_responses for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
