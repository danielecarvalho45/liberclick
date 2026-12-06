\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.expect_documentation_rejection(statement text, expected text) returns void
language plpgsql as $$
begin
 execute statement;
 raise exception 'unexpected acceptance: %', expected;
exception when check_violation or unique_violation or foreign_key_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=(select fixture from screening_fixtures where label='A');
 b jsonb:=(select fixture from screening_fixtures where label='B');
 company uuid:=(a->>'company_id')::uuid; unit uuid:=(a->>'branch_id')::uuid;
 sister uuid:=(a->>'sister')::uuid; patient uuid:=(a->>'patient_id')::uuid;
 requester uuid:=(a->>'staff_id')::uuid; category uuid:=(a->>'category_id')::uuid;
 record_id uuid; reviewer uuid; other_reviewer uuid; request uuid; denied uuid; first_entry uuid; corrected uuid;
 entry_sql text; correction_sql text; forced_time timestamptz:=now()-interval '1 day';
begin
 select id into record_id from lc_private.clinical_records where patient_id=patient;
 insert into public.staff(company_id,display_name) values(company,'Revisora fictícia') returning id into reviewer;
 insert into public.staff(company_id,display_name) values(company,'Outro profissional fictício') returning id into other_reviewer;
 insert into public.staff_branches(company_id,branch_id,staff_id)
 values(company,unit,reviewer),(company,sister,other_reviewer);
 insert into lc_private.clinical_access_purposes(code,description) values('fixture_082d','Finalidade fictícia');

 insert into lc_private.clinical_exception_requests(company_id,branch_id,patient_id,staff_id,purpose_code,reason,expires_at,documentation_action)
 values(company,unit,patient,requester,'fixture_082d','Fictícia',now()+interval '1 hour','late_entry')
 returning id into request;
 entry_sql:=format('insert into lc_private.clinical_record_entries
  (company_id,branch_id,patient_id,record_id,author_staff_id,category_id,entry_type,clinical_at,recorded_at,body,
   late_entry_reason,documentation_exception_id)
  values (%L,%%L,%L,%L,%L,%L,''progress'',%%L,%L,''Fictício'',%%L,%%L)',
  company,patient,record_id,requester,category,forced_time);
 perform pg_temp.expect_documentation_rejection(format(entry_sql,unit,forced_time,'Fictícia',request),
  'documentation exception is unavailable');
 perform pg_temp.expect_documentation_rejection(format(
  'update lc_private.clinical_exception_requests set status=''approved'',reviewed_by_staff_id=%L,review_reference=''Fictícia'' where id=%L',requester,request),
  'independent active reviewer');
 perform pg_temp.expect_documentation_rejection(format(
  'update lc_private.clinical_exception_requests set status=''approved'',reviewed_by_staff_id=%L,review_reference=''Fictícia'' where id=%L',other_reviewer,request),
  'independent active reviewer');
 perform pg_temp.expect_documentation_rejection(format(
  'update lc_private.clinical_exception_requests set status=''approved'',reviewed_by_staff_id=%L,review_reference=''Fictícia'' where id=%L',b->>'staff_id',request),
  'independent active reviewer');

 update lc_private.clinical_exception_requests set status='approved',reviewed_by_staff_id=reviewer,
  reviewed_at=forced_time,review_reference='Fictícia' where id=request;
 perform pg_temp.expect_documentation_rejection(format(entry_sql,sister,forced_time,'Fictícia',request),
  'documentation exception is unavailable');
 perform pg_temp.expect_documentation_rejection(format(entry_sql,unit,forced_time,null,request),
  'documentation exception is unavailable');
 perform pg_temp.expect_documentation_rejection(format(entry_sql,unit,now()+interval '1 hour','Fictícia',null),
  'Clinical event cannot be in future');
 perform pg_temp.expect_documentation_rejection(format(entry_sql,unit,forced_time,'  ',null),
  'clinical_entry_late_reason_check');
 execute format(entry_sql,unit,forced_time,'Fictícia',request)||' returning id' into first_entry;
 if not exists(select from lc_private.clinical_record_entries where id=first_entry and clinical_at=forced_time
    and recorded_at>=now() and documentation_exception_id=request)
  or not exists(select from lc_private.clinical_exception_requests where id=request and reviewed_at>=now()) then
  raise exception 'clinical or review timestamp mismatch';
 end if;

 correction_sql:=format('insert into lc_private.clinical_record_entries
  (company_id,branch_id,patient_id,record_id,author_staff_id,category_id,entry_type,clinical_at,body,
   previous_entry_id,correction_reason,documentation_exception_id)
  values (%L,%%L,%L,%L,%L,%L,''progress'',%L,''Fictício retificado'',%L,''Fictícia'',%%L)',
  company,patient,record_id,requester,category,forced_time,first_entry);
 perform pg_temp.expect_documentation_rejection(format(correction_sql,sister,null),'same unit');
 perform pg_temp.expect_documentation_rejection(format(correction_sql,unit,request),'documentation exception is unavailable');
 execute format(correction_sql,unit,null)||' returning id' into corrected;
 perform pg_temp.expect_documentation_rejection(format(correction_sql,unit,null),'previous_entry_id_key');
 perform pg_temp.expect_documentation_rejection(format(
  'update lc_private.clinical_record_entries set body=''edited'' where id=%L',first_entry),'immutable');
 if (select body from lc_private.clinical_record_entries where id=first_entry)<>'Fictício' then
  raise exception 'source clinical record changed';
 end if;
 perform pg_temp.expect_documentation_rejection(format(
  'update lc_private.clinical_exception_requests set reason=''edited'' where id=%L',request),'scope is immutable');
 update lc_private.clinical_exception_requests set status='cancelled',revoked_by_staff_id=reviewer,
  revocation_reference='Fictícia' where id=request;
 perform pg_temp.expect_documentation_rejection(format(entry_sql,unit,forced_time,'Fictícia',request),
  'documentation exception is unavailable');
 if not exists(select from lc_private.clinical_record_entries where id=first_entry and documentation_exception_id=request) then
  raise exception 'revocation removed historical provenance';
 end if;

 insert into lc_private.clinical_exception_requests(company_id,branch_id,patient_id,staff_id,purpose_code,reason,expires_at,documentation_action)
 values(company,unit,patient,requester,'fixture_082d','Fictícia',now()+interval '1 hour','late_entry')
 returning id into denied;
 update lc_private.clinical_exception_requests set status='denied',reviewed_by_staff_id=reviewer,
  review_reference='Fictícia' where id=denied;
 perform pg_temp.expect_documentation_rejection(format(entry_sql,unit,forced_time,'Fictícia',denied),
  'documentation exception is unavailable');
 end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.clinical_record_entries;
 raise exception 'authenticated unexpectedly read clinical entries';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
begin
 if exists (select from public.companies where name in ('Empresa ficticia A','Empresa ficticia B'))
  or exists (select from lc_private.clinical_access_purposes where code='fixture_082d') then
  raise exception 'fictitious records survived rollback';
 end if;
end
$$;
