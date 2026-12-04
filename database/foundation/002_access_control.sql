
create schema lc_private;
revoke all on schema lc_private from public, anon, authenticated;
grant usage on schema lc_private to authenticated;
alter table public.profiles add column active boolean not null default true;
create table public.platform_memberships (
 user_id uuid primary key references public.profiles(user_id),
 platform_role text not null check(platform_role in ('owner','support','auditor')),
 active boolean not null default true, created_at timestamptz not null default now()
);
create table public.department_memberships (
 company_id uuid not null, branch_id uuid not null, department_id uuid not null, user_id uuid not null,
 primary key(company_id,branch_id,department_id,user_id),
 foreign key(company_id,branch_id,department_id) references public.departments(company_id,branch_id,id),
 foreign key(company_id,user_id) references public.memberships(company_id,user_id)
);
create index department_memberships_user_idx on public.department_memberships(user_id,company_id,branch_id,department_id);
alter table public.permissions add column module_code text references public.modules(code),
 add column scope text not null default 'company' check(scope in ('company','branch','department'));
insert into public.permissions(code,description,scope,module_code) values
 ('company.manage','Gerenciar empresa','company',null),
 ('users.manage','Gerenciar usuários','company',null),
 ('roles.manage','Gerenciar funções','company',null),
 ('branches.manage','Gerenciar filiais','company',null),
 ('branding.manage','Gerenciar identidade visual','company',null),
 ('branch.manage','Gerenciar unidade','branch',null),
 ('department.manage','Gerenciar departamento','department',null),
 ('admin.read','Consultar módulo administrativo','branch','admin'),
 ('finance.read','Consultar módulo financeiro','branch','finance'),
 ('pos.read','Consultar módulo PDV','branch','pos'),
 ('hr.read','Consultar módulo RH','branch','hr'),
 ('logistics.read','Consultar módulo logística','branch','logistics'),
 ('audit.read','Consultar auditoria empresarial','company',null);
alter table public.platform_memberships enable row level security;
alter table public.department_memberships enable row level security;
revoke all on public.platform_memberships,public.department_memberships from public,anon,authenticated;
grant select on public.platform_memberships,public.department_memberships to authenticated;
create function lc_private.active_profile() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.profiles p where p.user_id=(select auth.uid()) and p.active)
$$;
create function lc_private.member_company(cid uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.memberships m join public.profiles p on p.user_id=m.user_id join public.companies c on c.id=m.company_id join public.roles r on r.company_id=m.company_id and r.id=m.role_id
 where m.company_id=cid and m.user_id=(select auth.uid()) and m.active and p.active and c.active and r.active)
$$;
create function lc_private.member_branch(cid uuid,bid uuid) returns boolean language sql stable security definer set search_path='' as $$
 select lc_private.member_company(cid) and exists(select 1 from public.branches b join public.memberships m on m.company_id=b.company_id
 where b.company_id=cid and b.id=bid and b.active and m.user_id=(select auth.uid()) and (m.all_branches or exists(select 1 from public.branch_memberships bm where bm.company_id=cid and bm.branch_id=bid and bm.user_id=m.user_id)))
$$;
create function lc_private.has_permission(cid uuid, pcode text, bid uuid default null, did uuid default null) returns boolean language sql stable security definer set search_path='' as $$
 select lc_private.member_company(cid) and exists (
 select 1 from public.memberships m join public.role_permissions rp on rp.company_id=m.company_id and rp.role_id=m.role_id join public.permissions p on p.code=rp.permission_code
 where m.company_id=cid and m.user_id=(select auth.uid()) and p.code=pcode
 and (p.module_code is null or exists(select 1 from public.company_modules cm where cm.company_id=cid and cm.module_code=p.module_code and cm.enabled))
 and ((p.scope='company' and m.all_branches and bid is null and did is null)
 or (p.scope='branch' and did is null and lc_private.member_branch(cid,bid))
 or (p.scope='department' and lc_private.member_branch(cid,bid) and exists(select 1 from public.departments d where d.company_id=cid and d.branch_id=bid and d.id=did and d.active) and (m.all_branches or exists(select 1 from public.department_memberships dm where dm.company_id=cid and dm.branch_id=bid and dm.department_id=did and dm.user_id=m.user_id))))
 )
$$;
revoke all on function lc_private.active_profile(),lc_private.member_company(uuid),lc_private.member_branch(uuid,uuid),lc_private.has_permission(uuid,text,uuid,uuid) from public,anon,authenticated;
grant execute on function lc_private.active_profile(),lc_private.member_company(uuid),lc_private.member_branch(uuid,uuid),lc_private.has_permission(uuid,text,uuid,uuid) to authenticated;
alter policy own_profile on public.profiles using(user_id=(select auth.uid()) and active);
alter policy own_memberships on public.memberships using(user_id=(select auth.uid()) and lc_private.member_company(company_id));
alter policy own_branch_memberships on public.branch_memberships using(user_id=(select auth.uid()) and lc_private.member_branch(company_id,branch_id));
alter policy member_company on public.companies using(lc_private.member_company(id));
alter policy member_branch on public.branches using(lc_private.member_branch(company_id,id));
alter policy member_department on public.departments using(active and lc_private.member_branch(company_id,branch_id));
alter policy member_modules on public.company_modules using(enabled and lc_private.member_company(company_id));
alter policy member_branding on public.company_branding using(lc_private.member_company(company_id));
create policy own_platform_membership on public.platform_memberships for select to authenticated using(user_id=(select auth.uid()) and active and lc_private.active_profile());
create policy own_department_membership on public.department_memberships for select to authenticated using(user_id=(select auth.uid()) and lc_private.member_branch(company_id,branch_id) and exists(select 1 from public.departments d where d.company_id=department_memberships.company_id and d.branch_id=department_memberships.branch_id and d.id=department_memberships.department_id and d.active));
