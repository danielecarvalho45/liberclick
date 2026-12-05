\set ON_ERROR_STOP on
begin;
\ir 082c_licensing_fixture.sql
do $$
declare
 co uuid:=pg_temp.fixture_id('a_company'); br uuid:=pg_temp.fixture_id('a_branch');
 sister uuid:=pg_temp.fixture_id('a_sister'); other_co uuid:=pg_temp.fixture_id('b_company');
 other_br uuid:=pg_temp.fixture_id('b_branch'); customer uuid:=pg_temp.fixture_id('a_customer');
 booking uuid:=pg_temp.fixture_id('a_booking'); calendar uuid:=pg_temp.fixture_id('a_calendar');
 service uuid:=pg_temp.fixture_id('a_service'); actor uuid:=pg_temp.fixture_id('a_user');
 company_role uuid:=pg_temp.fixture_id('a_role'); other_calendar uuid:=pg_temp.fixture_id('b_calendar');
 owner_claims text:=jsonb_build_object('sub',pg_temp.fixture_id('owner_user'),'session_id',pg_temp.fixture_id('owner_session'),'aal','aal2')::text;
 actor_claims text:=jsonb_build_object('sub',actor,'session_id',pg_temp.fixture_id('a_session'),'aal','aal2')::text;
 other_claims text:=jsonb_build_object('sub',pg_temp.fixture_id('b_user'),'session_id',pg_temp.fixture_id('b_session'),'aal','aal2')::text;
 today date:=(statement_timestamp() at time zone 'UTC')::date;
 start_at timestamptz:=now()+interval '1 hour'; end_at timestamptz:=now()+interval '2 hours';
 contract uuid; future_contract uuid; expired_contract uuid; plan uuid; expired_revision uuid; rev uuid; last_rev uuid;
 agenda jsonb:=jsonb_build_array(jsonb_build_object('module_code','scheduling','branch_id',br));
 complement jsonb:=jsonb_build_array(jsonb_build_object('module_code','admin','branch_id',br));
begin
 insert into lc_private.commercial_module_dependencies values ('admin','scheduling');
 insert into public.commercial_plans(code,name,monthly_amount_cents) values('fixture','Fictício',1) returning id into plan;
 insert into public.commercial_plan_modules values(plan,'scheduling'),(plan,'admin');

 perform set_config('request.jwt.claims',owner_claims,true);
 set local role authenticated;
 contract:=lc_private.register_active_contract(co,'fixture-initial',null,today,null,1,null,'fixture-agreement',agenda);
 future_contract:=lc_private.register_active_contract(other_co,'fixture-future',plan,today+1,null,1,null,'fixture-package',null);
 reset role;
 select id into rev from lc_private.contract_license_revisions where contract_id=contract;
 if (select count(*) from lc_private.contract_license_scope where contract_id=future_contract)<>2 then
  raise exception 'package snapshot incomplete';
 end if;
 if lc_private.module_is_entitled(other_co,other_br,'scheduling') then raise exception 'future contract prematurely active'; end if;
 if lc_private.module_is_entitled(co,sister,'scheduling') then raise exception 'unlicensed sister unit'; end if;

 insert into public.company_contracts(company_id,contract_number,status,starts_on,ends_on,monthly_amount_cents)
 values(other_co,'fixture-expired','active',today-7,today-1,1) returning id into expired_contract;
 insert into public.contract_modules values(other_co,expired_contract,'scheduling');
 insert into lc_private.contract_license_revisions(company_id,contract_id,revision_no,effective_on,agreement_ref)
 values(other_co,expired_contract,1,today-7,'fixture') returning id into expired_revision;
 insert into lc_private.contract_license_scope(company_id,contract_id,revision_id,module_code)
 values(other_co,expired_contract,expired_revision,'scheduling');
 insert into public.company_modules values(other_co,'scheduling',true);
 if lc_private.module_is_entitled(other_co,other_br,'scheduling') then raise exception 'expired contract or bare flag granted access'; end if;

 perform set_config('request.jwt.claims',actor_claims,true);
 set local role authenticated;
 begin
  perform lc_private.publish_contract_license(co,contract,today,'unauthorized',agenda,rev);
  raise exception 'professional could publish agreement';
 exception when insufficient_privilege then null; end;
 perform public.scheduling_register_customer(co,br,customer,'Cliente fictício');
 perform public.scheduling_register_customer(co,br,customer,'Cliente fictício');
 perform public.scheduling_book(co,br,booking,calendar,service,customer,start_at,end_at);
 perform public.scheduling_book(co,br,booking,calendar,service,customer,start_at,end_at);
 if (select count(*) from public.appointments where id=booking)<>1
  or (select count(*) from public.appointment_events where appointment_id=booking)<>1 then
  raise exception 'scheduling retry did not preserve exactly one booking and event';
 end if;
 begin
  insert into public.customers(company_id,display_name) values(co,'Forbidden');
  raise exception 'direct write authorized';
 exception when insufficient_privilege then null; end;
 begin
  perform public.scheduling_register_customer(co,sister,gen_random_uuid(),'Forbidden');
  raise exception 'unlicensed sister unit allowed an operation';
 exception when insufficient_privilege then null; end;
 begin
  perform public.scheduling_book(co,br,gen_random_uuid(),other_calendar,service,customer,start_at,end_at);
  raise exception 'unscoped calendar allowed an operation';
 exception when check_violation then null; end;
 reset role;

 perform set_config('request.jwt.claims',other_claims,true);
 set local role authenticated;
 if exists(select from public.appointments where id=booking) then raise exception 'other tenant read booking'; end if;
 reset role;
 delete from public.role_permissions where (company_id,role_id,permission_code)=(co,company_role,'scheduling.write');
 perform set_config('request.jwt.claims',actor_claims,true);
 set local role authenticated;
 begin
  perform public.scheduling_register_customer(co,br,gen_random_uuid(),'Forbidden');
  raise exception 'write without individual permission';
 exception when insufficient_privilege then null; end;
 reset role;
 insert into public.role_permissions values(co,company_role,'scheduling.write');

 perform set_config('request.jwt.claims',owner_claims,true);
 set local role authenticated;
 rev:=lc_private.publish_contract_license(co,contract,today,'expansion',agenda||complement,rev);
 reset role;
 perform set_config('request.jwt.claims',actor_claims,true);
 if not lc_private.has_permission(co,'admin.read',br)
  or not exists(select from public.customers where (company_id,id)=(co,customer)) then
  raise exception 'expanded module did not reuse customer';
 end if;

 perform set_config('request.jwt.claims',owner_claims,true);
 set local role authenticated;
 rev:=lc_private.publish_contract_license(co,contract,today,'prerequisite removed',complement,rev);
 reset role;
 if lc_private.module_is_entitled(co,br,'admin') then raise exception 'module without prerequisite admitted'; end if;
 perform set_config('request.jwt.claims',actor_claims,true);
 set local role authenticated;
 if exists(select from public.appointments where id=booking) then raise exception 'reduction did not hide appointments'; end if;
 begin
  perform public.scheduling_book(co,br,gen_random_uuid(),calendar,service,customer,start_at,end_at);
  raise exception 'write survived reduction';
 exception when insufficient_privilege then null; end;
 reset role;
 if not exists(select from public.appointments where id=booking) then raise exception 'historic booking lost'; end if;
 insert into lc_private.appointment_residual_access(company_id,branch_id,appointment_id,user_id,authorization_ref,valid_from,valid_until)
 values(co,br,booking,actor,'fixture',now()-interval '1 hour',now()+interval '1 hour');
 set local role authenticated;
 if not exists(select from public.appointments where id=booking)
  or exists(select from public.appointment_participants where appointment_id=booking) then
  raise exception 'residual access was not limited to an authorized appointment';
 end if;
 reset role;
 update lc_private.appointment_residual_access set revoked_at=now() where appointment_id=booking;
 set local role authenticated;
 if exists(select from public.appointments where id=booking) then raise exception 'residual revocation ineffective'; end if;
 reset role;

 perform set_config('request.jwt.claims',owner_claims,true);
 set local role authenticated;
 last_rev:=lc_private.publish_contract_license(co,contract,today,'reactivation',agenda,rev);
 begin
  perform lc_private.publish_contract_license(co,contract,today,'stale',agenda,rev);
  raise exception 'stale revision accepted';
 exception when serialization_failure then null; end;
 rev:=lc_private.publish_contract_license(co,contract,today+1,'future reduction','[]',last_rev);
 reset role;
 if not lc_private.module_is_entitled(co,br,'scheduling') then raise exception 'future reduction applied too early'; end if;
 perform set_config('request.jwt.claims',actor_claims,true);
 set local role authenticated;
 if (select count(*) from public.customers where id=customer)<>1
  or (select count(*) from public.appointments where id=booking)<>1 then
  raise exception 'reactivation did not reuse customer and booking';
 end if;
 reset role;
 update public.company_contracts set status='suspended' where id=contract;
 if lc_private.module_is_entitled(co,br,'scheduling') then raise exception 'suspended contract granted access'; end if;
 if (select count(*) from public.audit_events where action='license_revision_published' and company_id=co)<>5 then
  raise exception 'missing revision audit history';
 end if;
end
$$;
rollback;

do $$
begin
 if exists(select from public.companies where name in ('Ficticia a','Ficticia b')) then
  raise exception 'fixture survived rollback';
 end if;
end
$$;
