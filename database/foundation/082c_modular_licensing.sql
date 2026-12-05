-- 082c: shared commercial entitlement and scheduling reference; independent of 083.
-- Existing tenants require explicit reconciliation before changing the historical flag semantics.
lock table public.company_contracts,public.company_modules in share row exclusive mode;
do $$
begin
 if exists(select from public.company_contracts) or exists(select from public.company_modules) then
  raise exception 'reconcile existing contracts and module activations before 082c';
 end if;
end
$$;

alter table public.audit_events add column commercial_details jsonb;

insert into public.modules(code,name) values ('scheduling','Agendamento');
insert into public.permissions(code,description,scope,module_code) values
 ('scheduling.read','Consultar agenda e cadastros necessários','branch','scheduling'),
 ('scheduling.write','Cadastrar cliente e agendamento de referência','branch','scheduling'),
 ('scheduling.history.read','Consultar agendamento sob autorização residual','branch',null);

create table lc_private.contract_license_revisions (
 company_id uuid not null,
 contract_id uuid not null,
 id uuid not null default gen_random_uuid(),
 effective_on date not null,
 revision_no bigint not null check(revision_no>0),
 agreement_ref text not null check (length(btrim(agreement_ref))>0),
 recorded_at timestamptz not null default now(),
 primary key(company_id,contract_id,id),
 unique(company_id,contract_id,revision_no),
 foreign key(company_id,contract_id) references public.company_contracts(company_id,id)
);
create index contract_license_revisions_effective_idx
 on lc_private.contract_license_revisions(company_id,contract_id,effective_on desc,revision_no desc);

create table lc_private.contract_license_scope (
 company_id uuid not null,
 contract_id uuid not null,
 revision_id uuid not null,
 module_code text not null,
 branch_id uuid,
 constraint contract_license_scope_key
   unique nulls not distinct(company_id,contract_id,revision_id,module_code,branch_id),
 id uuid primary key default gen_random_uuid(),
 foreign key(company_id,contract_id,revision_id)
   references lc_private.contract_license_revisions(company_id,contract_id,id),
 foreign key(company_id,contract_id,module_code)
   references public.contract_modules(company_id,contract_id,module_code),
 foreign key(company_id,branch_id) references public.branches(company_id,id)
);
create index contract_license_scope_item_idx on lc_private.contract_license_scope(company_id,contract_id,module_code);
create index contract_license_scope_branch_idx on lc_private.contract_license_scope(company_id,branch_id)
 where branch_id is not null;

create table lc_private.commercial_module_dependencies (
 module_code text not null references public.modules(code),
 prerequisite_code text not null references public.modules(code),
 primary key(module_code,prerequisite_code),
 check(module_code<>prerequisite_code)
);
create index commercial_module_dependencies_prerequisite_idx
 on lc_private.commercial_module_dependencies(prerequisite_code);

create table lc_private.appointment_residual_access (
 company_id uuid not null,
 branch_id uuid not null,
 appointment_id uuid not null,
 user_id uuid not null,
 authorization_ref text not null check(length(btrim(authorization_ref))>0),
 valid_from timestamptz not null,
 valid_until timestamptz not null check(valid_until>valid_from),
 revoked_at timestamptz,
 primary key(company_id,branch_id,appointment_id,user_id,valid_from),
 foreign key(company_id,branch_id,appointment_id) references public.appointments(company_id,branch_id,id),
 foreign key(company_id,user_id) references public.memberships(company_id,user_id)
);
create index appointment_residual_user_idx on lc_private.appointment_residual_access(company_id,user_id);
alter table lc_private.contract_license_revisions enable row level security;
alter table lc_private.contract_license_scope enable row level security;
alter table lc_private.commercial_module_dependencies enable row level security;
alter table lc_private.appointment_residual_access enable row level security;
revoke all on lc_private.contract_license_revisions,lc_private.contract_license_scope,
 lc_private.commercial_module_dependencies,lc_private.appointment_residual_access
 from public,anon,authenticated,service_role;

create function lc_private.commercial_history_guard()
returns trigger language plpgsql set search_path='' as $$
begin
 if TG_TABLE_NAME='appointment_residual_access' and TG_OP='UPDATE' then
  if old.revoked_at is null and new.revoked_at is not null
   and (to_jsonb(new)-'revoked_at')=(to_jsonb(old)-'revoked_at') then
   return new;
  end if;
 end if;
 raise exception 'immutable licensing history' using errcode='23514';
end
$$;
create trigger contract_license_revisions_history before update or delete on lc_private.contract_license_revisions
 for each row execute function lc_private.commercial_history_guard();
create trigger contract_license_scope_history before update or delete on lc_private.contract_license_scope
 for each row execute function lc_private.commercial_history_guard();
create trigger appointment_residual_history before update or delete on lc_private.appointment_residual_access
 for each row execute function lc_private.commercial_history_guard();

-- Explicit active/suspended status and date bounds gate the whole contract.
-- Terms are read at statement time using the commercial calendar's UTC date.
create function lc_private.module_is_entitled(p_company uuid,p_branch uuid,p_module text)
returns boolean language sql stable security invoker set search_path='' as $$
 with recursive required(code,path,cycle) as (
  select p_module,array[p_module],false
  union all
  select d.prerequisite_code,r.path||d.prerequisite_code,d.prerequisite_code=any(r.path)
  from required r join lc_private.commercial_module_dependencies d on d.module_code=r.code
  where not r.cycle
 ), eligible as (
  select c.id, revision.id as revision_id
  from public.company_contracts c
  cross join lateral (
   select r.id from lc_private.contract_license_revisions r
   where (r.company_id,r.contract_id)=(c.company_id,c.id)
    and r.effective_on<=(statement_timestamp() at time zone 'UTC')::date
   order by r.effective_on desc,r.revision_no desc limit 1
  ) revision
  where c.company_id=p_company and c.status='active'
   and c.starts_on<=(statement_timestamp() at time zone 'UTC')::date
   and (c.ends_on is null or c.ends_on>=(statement_timestamp() at time zone 'UTC')::date)
 )
 select (p_branch is null or exists(
  select from public.branches b where (b.company_id,b.id)=(p_company,p_branch) and b.active
 )) and not exists (
  select from required r
  where r.cycle or exists (
   select from public.company_modules m where (m.company_id,m.module_code)=(p_company,r.code) and not m.enabled
  ) or not exists(
   select from eligible c join lc_private.contract_license_scope s
     on (s.company_id,s.contract_id,s.revision_id)=(p_company,c.id,c.revision_id)
   where s.module_code=r.code and (s.branch_id is null or s.branch_id=p_branch)
  )
 )
$$;

-- Restricted to the platform owner and an MFA session; separate from company operations.
-- NULL selection copies all modules from the chosen plan with company-wide scope.
-- An explicit empty array is a complete revision with no rights.
create function lc_private.publish_contract_license(
 p_company uuid,p_contract uuid,p_effective_on date,p_agreement_ref text,p_selection jsonb,p_expected_revision uuid
) returns uuid language plpgsql security definer set search_path='' as $$
declare c public.company_contracts%rowtype; prior lc_private.contract_license_revisions%rowtype;
 selection jsonb:=p_selection; revision uuid;
begin
 if not lc_private.is_platform_owner() then
  raise exception 'platform owner authorization required' using errcode='42501';
 end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'licensing writes require read committed' using errcode='25001';
 end if;
 perform 1 from public.companies where id=p_company for update;
 select * into c from public.company_contracts where (company_id,id)=(p_company,p_contract);
 if c.id is null or c.status not in ('draft','active','suspended')
   or p_effective_on is null or p_effective_on<(statement_timestamp() at time zone 'UTC')::date
   or p_effective_on<c.starts_on or (c.ends_on is not null and p_effective_on>c.ends_on) then
  raise exception 'invalid contract or effective date' using errcode='23514';
 end if;
 select * into prior from lc_private.contract_license_revisions
 where (company_id,contract_id)=(p_company,p_contract) order by revision_no desc limit 1;
 if prior.id is distinct from p_expected_revision then
  raise exception 'contract revision changed; reload the current revision' using errcode='40001';
 end if;
 if prior.id is not null and p_effective_on<prior.effective_on then
  raise exception 'new revision cannot precede the latest recorded effective date' using errcode='23514';
 end if;
 if selection is null then
  select jsonb_agg(jsonb_build_object('module_code',m.module_code)) into selection
   from public.commercial_plan_modules m join public.commercial_plans p on p.id=m.plan_id
   where m.plan_id=c.plan_id and p.active;
 end if;
 if jsonb_typeof(selection) is distinct from 'array' then
  raise exception 'explicit module scopes or a populated plan required' using errcode='23514';
 end if;
 if exists (
  select from jsonb_to_recordset(selection) as s(module_code text,branch_id uuid)
  where s.module_code is null or (s.branch_id is not null and not exists (
   select from public.branches b where (b.company_id,b.id)=(p_company,s.branch_id) and b.active
  ))
 ) then raise exception 'invalid contract module or unit' using errcode='23514'; end if;
 insert into public.contract_modules(company_id,contract_id,module_code)
 select distinct p_company,p_contract,s.module_code
 from jsonb_to_recordset(selection) as s(module_code text,branch_id uuid)
 on conflict do nothing;
 insert into lc_private.contract_license_revisions(company_id,contract_id,effective_on,revision_no,agreement_ref)
 values(p_company,p_contract,p_effective_on,coalesce(prior.revision_no,0)+1,p_agreement_ref) returning id into revision;
 insert into lc_private.contract_license_scope(company_id,contract_id,revision_id,module_code,branch_id)
 select p_company,p_contract,revision,s.module_code,s.branch_id
 from jsonb_to_recordset(selection) as s(module_code text,branch_id uuid);
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id)
 values(p_company,auth.uid(),'license_revision_published','contract_license_revision',revision);
 return revision;
end
$$;

create function lc_private.register_active_contract(
 p_company uuid,p_contract_number text,p_plan uuid,p_starts_on date,p_ends_on date,
 p_monthly_amount_cents bigint,p_billing_day smallint,p_agreement_ref text,p_selection jsonb
) returns uuid language plpgsql security definer set search_path='' as $$
declare contract uuid;
begin
 if not lc_private.is_platform_owner() then
  raise exception 'platform owner authorization required' using errcode='42501';
 end if;
 insert into public.company_contracts(company_id,contract_number,plan_id,status,starts_on,ends_on,
  monthly_amount_cents,billing_day)
 values(p_company,p_contract_number,p_plan,'active',p_starts_on,p_ends_on,p_monthly_amount_cents,p_billing_day)
 returning id into contract;
 perform lc_private.publish_contract_license(p_company,contract,p_starts_on,p_agreement_ref,p_selection,null);
 return contract;
end
$$;
revoke all on function lc_private.register_active_contract(uuid,text,uuid,date,date,bigint,smallint,text,jsonb)
 from public,anon,authenticated,service_role;
grant execute on function lc_private.register_active_contract(uuid,text,uuid,date,date,bigint,smallint,text,jsonb)
 to authenticated;

create function lc_private.commercial_state_guard()
returns trigger language plpgsql set search_path='' as $$
declare co uuid; contract uuid;
begin
 if TG_OP='DELETE' then co:=old.company_id; else co:=new.company_id; end if;
 perform 1 from public.companies where id=co for update;
 if TG_TABLE_NAME='company_contracts' then
  if TG_OP='UPDATE' then
   if (new.company_id,new.id) is distinct from (old.company_id,old.id) then
    raise exception 'contract identity may not be reassigned' using errcode='23514';
   end if;
   if exists(select from lc_private.contract_license_revisions r where (r.company_id,r.contract_id)=(co,new.id))
    and (new.plan_id,new.starts_on,new.monthly_amount_cents,new.currency,new.contract_number) is distinct from
        (old.plan_id,old.starts_on,old.monthly_amount_cents,old.currency,old.contract_number) then
    raise exception 'signed contract terms require a separate contract' using errcode='23514';
   end if;
  end if;
  if TG_OP='DELETE' then contract:=old.id; else contract:=new.id; end if;
  insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id,commercial_details)
  values(co,auth.uid(),'contract_'||lower(TG_OP),'company_contract',contract,
   jsonb_build_object('old_status',old.status,'new_status',new.status,
    'old_ends_on',old.ends_on,'new_ends_on',new.ends_on,'starts_on',coalesce(new.starts_on,old.starts_on)));
 elsif TG_TABLE_NAME='company_modules' then
  if TG_OP='UPDATE' and (new.company_id,new.module_code) is distinct from (old.company_id,old.module_code) then
   raise exception 'module override identity may not be reassigned' using errcode='23514';
  end if;
  insert into public.audit_events(company_id,actor_id,action,entity_type,commercial_details)
  values(co,auth.uid(),'module_override_'||lower(TG_OP),'company_modules',
   jsonb_build_object('module_code',coalesce(new.module_code,old.module_code),
    'old_enabled',old.enabled,'new_enabled',new.enabled));
 else
  insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id)
  values(co,auth.uid(),'appointment_residual_'||lower(TG_OP),'appointment',new.appointment_id);
 end if;
 if TG_OP='DELETE' then return old; end if;
 return new;
end
$$;
-- The existing privileged writers retain their grants; the guard writes protected audit rows.
alter function lc_private.commercial_state_guard() security definer;
create trigger commercial_contract_state before insert or update or delete on public.company_contracts
 for each row execute function lc_private.commercial_state_guard();
create trigger commercial_module_override before insert or update or delete on public.company_modules
 for each row execute function lc_private.commercial_state_guard();
create trigger commercial_appointment_custody before insert or update on lc_private.appointment_residual_access
 for each row execute function lc_private.commercial_state_guard();

create function lc_private.may_read_residual_appointment(p_company uuid,p_branch uuid,p_appointment uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select lc_private.has_permission(p_company,'scheduling.history.read',p_branch) and exists (
  select from lc_private.appointment_residual_access x
  where (x.company_id,x.branch_id,x.appointment_id,x.user_id)=(p_company,p_branch,p_appointment,(select auth.uid()))
   and x.valid_from<=statement_timestamp() and statement_timestamp()<x.valid_until and x.revoked_at is null
 )
$$;

create or replace function lc_private.has_permission(cid uuid, pcode text, bid uuid default null, did uuid default null) returns boolean language sql stable security definer set search_path='' as $$
 select lc_private.member_company(cid) and exists (
 select 1 from public.memberships m join public.role_permissions rp on rp.company_id=m.company_id and rp.role_id=m.role_id join public.permissions p on p.code=rp.permission_code
 where m.company_id=cid and m.user_id=(select auth.uid()) and p.code=pcode
 and (p.module_code is null or lc_private.module_is_entitled(cid,bid,p.module_code))
 and ((p.scope='company' and m.all_branches and bid is null and did is null)
 or (p.scope='branch' and did is null and lc_private.member_branch(cid,bid))
 or (p.scope='department' and lc_private.member_branch(cid,bid) and exists(select 1 from public.departments d where d.company_id=cid and d.branch_id=bid and d.id=did and d.active) and (m.all_branches or exists(select 1 from public.department_memberships dm where dm.company_id=cid and dm.branch_id=bid and dm.department_id=did and dm.user_id=m.user_id))))
 )
$$;

alter policy admin_branch_read on public.calendars
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.calendar_weekly_availability
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.calendar_date_exceptions
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.calendar_blocks
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.appointment_series
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.appointments
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id) or lc_private.may_read_residual_appointment(company_id,branch_id,id));
alter policy admin_branch_read on public.appointment_participants
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.appointment_resources
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.appointment_events
 using (lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.customer_branches
 using (lc_private.has_permission(company_id,'admin.read',branch_id)
     or lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.branch_services
 using (lc_private.has_permission(company_id,'admin.read',branch_id)
     or lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.staff_branches
 using (lc_private.has_permission(company_id,'admin.read',branch_id)
     or lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.staff_services
 using (lc_private.has_permission(company_id,'admin.read',branch_id)
     or lc_private.has_permission(company_id,'scheduling.read',branch_id));
alter policy admin_branch_read on public.operational_resources
 using (lc_private.has_permission(company_id,'admin.read',branch_id)
     or lc_private.has_permission(company_id,'scheduling.read',branch_id));

-- Prevent an API service key from bypassing the reference module's access policies.
-- Trusted database operators retain access for authorized maintenance.
revoke all on public.calendars,public.calendar_weekly_availability,
 public.calendar_date_exceptions,public.calendar_blocks,public.appointment_series,
 public.appointments,public.appointment_participants,public.appointment_resources,
 public.appointment_events from service_role;

-- Direct table DML remains unavailable to clients. RPC statements authorize before touching records.
create function lc_private.require_scheduling_write(p_company uuid,p_branch uuid)
returns void language plpgsql security invoker set search_path='' as $$
begin
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'scheduling writes require read committed' using errcode='25001';
 end if;
 if not lc_private.has_permission(p_company,'scheduling.write',p_branch) then
  raise exception 'scheduling operation not authorized' using errcode='42501';
 end if;
 perform 1 from public.companies where id=p_company for share;
 if not lc_private.has_permission(p_company,'scheduling.write',p_branch) then
  raise exception 'scheduling operation not authorized' using errcode='42501';
 end if;
end
$$;

create function lc_private.scheduling_register_customer(p_company uuid,p_branch uuid,p_id uuid,p_name text)
returns uuid language plpgsql security definer set search_path='' as $$
begin
 perform lc_private.require_scheduling_write(p_company,p_branch);
 insert into public.customers(id,company_id,display_name)
 values(p_id,p_company,p_name) on conflict (id) do nothing;
 if found then
  insert into public.customer_branches(company_id,branch_id,customer_id) values(p_company,p_branch,p_id);
 elsif not exists (
  select from public.customers c join public.customer_branches b on (b.company_id,b.customer_id)=(c.company_id,c.id)
  where (c.company_id,b.branch_id,c.id,c.display_name)=(p_company,p_branch,p_id,p_name)
   and c.active and b.active
 ) then
  raise exception 'customer request identifier already used' using errcode='23505';
 end if;
 return p_id;
end
$$;

create function lc_private.scheduling_book(
 p_company uuid,p_branch uuid,p_id uuid,p_calendar uuid,p_service uuid,p_customer uuid,
 p_start timestamptz,p_end timestamptz
) returns uuid language plpgsql security definer set search_path='' as $$
declare actor uuid := auth.uid(); professional uuid;
begin
 perform lc_private.require_scheduling_write(p_company,p_branch);
 select cal.staff_id into professional
 from public.calendars cal
 join public.staff st on (st.company_id,st.id)=(cal.company_id,cal.staff_id)
 join public.staff_branches sb on (sb.company_id,sb.branch_id,sb.staff_id)=(cal.company_id,cal.branch_id,cal.staff_id)
 join public.staff_services ss on (ss.company_id,ss.branch_id,ss.staff_id)=(cal.company_id,cal.branch_id,cal.staff_id)
 join public.branch_services bs on (bs.company_id,bs.branch_id,bs.service_id)=(ss.company_id,ss.branch_id,ss.service_id)
 join public.services svc on (svc.company_id,svc.id)=(bs.company_id,bs.service_id)
 where (cal.company_id,cal.branch_id,cal.id,ss.service_id)=(p_company,p_branch,p_calendar,p_service)
  and cal.active and st.active and sb.active and ss.active and bs.active and svc.active;
 if professional is null or not exists(
  select from public.customer_branches b join public.customers c on (c.company_id,c.id)=(b.company_id,b.customer_id)
  where (b.company_id,b.branch_id,b.customer_id)=(p_company,p_branch,p_customer) and b.active and c.active
 ) then raise exception 'invalid scheduling references' using errcode='23514'; end if;
 insert into public.appointments(id,company_id,branch_id,calendar_id,staff_id,service_id,starts_at,ends_at)
 values(p_id,p_company,p_branch,p_calendar,professional,p_service,p_start,p_end) on conflict (id) do nothing;
 if found then
  insert into public.appointment_participants(company_id,branch_id,appointment_id,customer_id)
  values(p_company,p_branch,p_id,p_customer);
  insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code)
  values(p_company,p_branch,p_id,actor,'created');
 elsif not exists (
  select from public.appointments a join public.appointment_participants b
    on (b.company_id,b.branch_id,b.appointment_id)=(a.company_id,a.branch_id,a.id)
  where (a.company_id,a.branch_id,a.id,a.calendar_id,a.service_id,b.customer_id,a.starts_at,a.ends_at)=
    (p_company,p_branch,p_id,p_calendar,p_service,p_customer,p_start,p_end)
 ) then raise exception 'appointment request identifier already used' using errcode='23505'; end if;
 return p_id;
end
$$;

create function public.scheduling_register_customer(p_company uuid,p_branch uuid,p_id uuid,p_name text)
returns uuid language sql security invoker set search_path='' as $$
 select lc_private.scheduling_register_customer(p_company,p_branch,p_id,p_name)
$$;
create function public.scheduling_book(
 p_company uuid,p_branch uuid,p_id uuid,p_calendar uuid,p_service uuid,p_customer uuid,
 p_start timestamptz,p_end timestamptz
) returns uuid language sql security invoker set search_path='' as $$
 select lc_private.scheduling_book(p_company,p_branch,p_id,p_calendar,p_service,p_customer,p_start,p_end)
$$;

revoke all on function lc_private.module_is_entitled(uuid,uuid,text),
 lc_private.commercial_history_guard(),lc_private.commercial_state_guard(),
 lc_private.publish_contract_license(uuid,uuid,date,text,jsonb,uuid),
 lc_private.may_read_residual_appointment(uuid,uuid,uuid),lc_private.require_scheduling_write(uuid,uuid),
 lc_private.scheduling_register_customer(uuid,uuid,uuid,text),public.scheduling_register_customer(uuid,uuid,uuid,text),
 lc_private.scheduling_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz),
 public.scheduling_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz)
 from public,anon,authenticated,service_role;
grant execute on function lc_private.publish_contract_license(uuid,uuid,date,text,jsonb,uuid),
 lc_private.may_read_residual_appointment(uuid,uuid,uuid),
 lc_private.scheduling_register_customer(uuid,uuid,uuid,text),public.scheduling_register_customer(uuid,uuid,uuid,text),
 lc_private.scheduling_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz),
 public.scheduling_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz) to authenticated;

CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.contract_license_revisions,lc_private.contract_license_scope,lc_private.commercial_module_dependencies,lc_private.appointment_residual_access,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_oncology_screening_protocols,lc_private.municipal_oncology_screening_campaigns,lc_private.municipal_oncology_screening_cases,lc_private.municipal_oncology_screening_events,lc_private.municipal_oncology_cases,lc_private.municipal_oncology_case_events,lc_private.municipal_specialty_offerings,lc_private.municipal_specialty_cases,lc_private.municipal_specialty_events,lc_private.municipal_telehealth_sessions,lc_private.municipal_telehealth_participants,lc_private.municipal_telehealth_events,lc_private.municipal_nutrition_cases,lc_private.municipal_nutrition_reviews,lc_private.municipal_nutrition_group_actions,lc_private.municipal_school_sites,lc_private.municipal_school_aps_links,lc_private.municipal_school_actions,lc_private.municipal_school_health_followups,lc_private.municipal_oral_care_cases,lc_private.municipal_odontogram_findings,lc_private.municipal_oral_care_events,lc_private.municipal_chronic_enrollments,lc_private.municipal_chronic_reviews,lc_private.municipal_adult_care_enrollments,lc_private.municipal_adult_care_assessments,lc_private.municipal_adult_care_events,lc_private.municipal_child_enrollments,lc_private.municipal_child_assessments,lc_private.municipal_child_followup_events,lc_private.municipal_maternal_episodes,lc_private.municipal_maternal_events,lc_private.municipal_maternal_births,lc_private.municipal_maternal_newborn_links,lc_private.municipal_care_pathways,lc_private.municipal_care_pathway_versions,lc_private.municipal_care_pathway_enrollments,lc_private.municipal_care_pathway_events,lc_private.municipal_aps_units,lc_private.municipal_aps_teams,lc_private.municipal_aps_team_members,lc_private.municipal_aps_team_areas,lc_private.municipal_aps_citizen_links,lc_private.municipal_aps_support_links,lc_private.municipal_acs_assignments,lc_private.municipal_ace_agents,lc_private.municipal_ace_assignments,lc_private.municipal_field_routes,lc_private.municipal_field_visits,lc_private.municipal_visit_locations,lc_private.municipal_execution_settlements,lc_private.municipal_sus_authorization_links,lc_private.municipal_sus_document_requirements,lc_private.municipal_sus_document_evidence,lc_private.municipal_sus_document_events,lc_private.municipal_sus_authorization_item_links,lc_private.municipal_sus_authorization_reviews,lc_private.municipal_attendance_returns,lc_private.municipal_counterreferences,lc_private.municipal_counterreference_followups,lc_private.municipal_booking_evidence,lc_private.municipal_booking_discrepancies,lc_private.municipal_booking_confirmations,lc_private.municipal_contingency_reservations,lc_private.municipal_contingency_releases,lc_private.municipal_contingency_links,lc_private.municipal_contingency_link_revocations,lc_private.municipal_contingency_email_attempts,lc_private.municipal_portal_delegations,lc_private.municipal_portal_revocations,lc_private.municipal_portal_referrals,lc_private.municipal_portal_responses,lc_private.municipal_exchange_contracts,lc_private.municipal_exchange_messages,lc_private.municipal_exchange_attempts,lc_private.municipal_regulation_offers,lc_private.municipal_regulation_quota_balances,lc_private.municipal_regulation_quota_movements,lc_private.municipal_regulation_demand_items,lc_private.municipal_regulation_queue_entries,lc_private.municipal_regulation_queue_withdrawals,lc_private.municipal_regulation_protocols,lc_private.municipal_regulation_protocol_versions,lc_private.municipal_regulation_priority_criteria,lc_private.municipal_regulation_classifications,lc_private.municipal_regulation_complement_requests,lc_private.municipal_regulation_complement_responses,lc_private.municipal_regulation_deadlines,lc_private.municipal_regulation_centers,lc_private.municipal_regulators,lc_private.municipal_regulation_requests,lc_private.municipal_regulation_assignments,lc_private.municipal_regulation_events,lc_private.municipal_offline_operations,lc_private.municipal_epidemiology_monthly,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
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
