create role authenticator login noinherit;
grant anon, authenticated, service_role to authenticator;
create table public.lic_test_fixture(key text primary key, id uuid not null);
revoke all on public.lic_test_fixture from public,anon,authenticated;

create function pg_temp.fixture_id(p_key text) returns uuid language sql stable as $$
 select id from public.lic_test_fixture where key=p_key
$$;
create function pg_temp.licensing_fixture(label text) returns void language plpgsql as $$
declare co uuid; br uuid; sister uuid; u uuid; sid uuid; r uuid; professional uuid; service uuid; calendar uuid;
begin
 insert into public.companies(name) values('Ficticia '||label) returning id into co;
 insert into public.branches(company_id,name) values(co,'Unidade principal') returning id into br;
 insert into public.branches(company_id,name) values(co,'Unidade irmã') returning id into sister;
 insert into auth.users(id) values(gen_random_uuid()) returning id into u;
 insert into auth.sessions(id,user_id,aal) values(gen_random_uuid(),u,'aal2') returning id into sid;
 insert into public.profiles(user_id,display_name) values(u,'Pessoa fictícia');
 insert into public.roles(company_id,name) values(co,'Equipe fictícia') returning id into r;
 insert into public.memberships(company_id,user_id,role_id,all_branches) values(co,u,r,true);
 insert into public.company_auth_policies(company_id,preferred_method) values(co,'password');
 insert into lc_private.company_session_authorizations(company_id,user_id,session_id,policy_version,authorized_at,expires_at)
 values(co,u,sid,1,now()-interval '1 day',now()+interval '1 day');
 insert into public.role_permissions(company_id,role_id,permission_code)
 select co,r,code from unnest(array['scheduling.read','scheduling.write','scheduling.history.read',
  'admin.read','pos.read','finance.read']) code;
 insert into public.staff(company_id,display_name) values(co,'Profissional fictício') returning id into professional;
 insert into public.staff_branches(company_id,branch_id,staff_id) values(co,br,professional),(co,sister,professional);
 insert into public.services(company_id,name) values(co,'Serviço fictício') returning id into service;
 insert into public.branch_services(company_id,branch_id,service_id) values(co,br,service),(co,sister,service);
 insert into public.staff_services(company_id,branch_id,staff_id,service_id)
 values(co,br,professional,service),(co,sister,professional,service);
 insert into public.calendars(company_id,branch_id,staff_id,name)
 values(co,br,professional,'Agenda fictícia') returning id into calendar;
 insert into public.lic_test_fixture values
  (label||'_company',co),(label||'_branch',br),(label||'_sister',sister),(label||'_user',u),
  (label||'_session',sid),(label||'_role',r),(label||'_service',service),(label||'_calendar',calendar),
  (label||'_customer',gen_random_uuid()),(label||'_booking',gen_random_uuid());
end
$$;
select pg_temp.licensing_fixture('a'),pg_temp.licensing_fixture('b');
do $$
declare u uuid; s uuid;
begin
 insert into auth.users(id) values(gen_random_uuid()) returning id into u;
 insert into public.profiles(user_id,display_name) values(u,'Gestora fictícia');
 insert into public.platform_memberships(user_id,platform_role) values(u,'owner');
 insert into auth.sessions(id,user_id,aal) values(gen_random_uuid(),u,'aal2') returning id into s;
 insert into public.lic_test_fixture values('owner_user',u),('owner_session',s);
end
$$;
