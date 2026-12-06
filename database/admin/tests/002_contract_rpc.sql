begin;
do $$
declare co uuid; other uuid; u uuid; sid uuid; c uuid; rev uuid; today date:=(statement_timestamp() at time zone 'UTC')::date;
begin
 insert into public.companies(name) values('Ficticia Admin 02 A') returning id into co;
 insert into public.companies(name) values('Ficticia Admin 02 B') returning id into other;
 insert into auth.users(id) values(gen_random_uuid()) returning id into u;
 insert into public.profiles(user_id,display_name) values(u,'Gestora fictícia');
 insert into public.platform_memberships(user_id,platform_role) values(u,'owner');
 insert into auth.sessions(id,user_id,aal) values(gen_random_uuid(),u,'aal2') returning id into sid;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'session_id',sid,'aal','aal2','role','authenticated')::text,true);
 c:=public.admin_register_contract(co,'FICTICIO-'||co::text,null,today,null,0,1::smallint,'teste ficticio',jsonb_build_array(jsonb_build_object('module_code','admin')));
 if not lc_private.module_is_entitled(co,null,'admin') or lc_private.module_is_entitled(other,null,'admin') then raise exception 'isolation/activation failed'; end if;
 select id into rev from lc_private.contract_license_revisions where company_id=co and contract_id=c;
 begin
 perform public.admin_publish_license(other,c,today,'invalid','[]'::jsonb,rev);
 raise exception 'cross-company accepted';
 exception when check_violation then null; end;
 perform public.admin_publish_license(co,c,today,'reduction','[]'::jsonb,rev);
 if lc_private.module_is_entitled(co,null,'admin') then raise exception 'reduction failed'; end if;
 begin
 perform public.admin_publish_license(co,c,today,'stale','[]'::jsonb,rev);
 raise exception 'stale accepted';
 exception when serialization_failure then null; end;
 perform set_config('request.jwt.claims','{}',true);
 begin
 perform public.admin_register_contract(other,'NEGATIVE',null,today,null,0,1::smallint,'invalid','[]'::jsonb);
 raise exception 'unauthorized accepted';
 exception when insufficient_privilege then null; end;
end $$;
select 'admin02 SQL tests passed' as result;
rollback;