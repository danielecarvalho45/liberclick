-- Load the 088 fixture preamble in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.team_event(f jsonb,k text,member_id uuid,category uuid,specialty uuid,assignment uuid,prior_event uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,oncology_team_staff_id,oncology_team_category_id,
  oncology_team_specialty_id,oncology_team_care_assignment_id,oncology_team_prior_event_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),k,clock_timestamp(),'Fictício',
  member_id,category,specialty,assignment,prior_event) returning id
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture((select fixture from screening_fixtures where label='A'));
 b jsonb:=pg_temp.queue_clinical_fixture((select fixture from screening_fixtures where label='B'));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 actor uuid:=(a->>'staff_id')::uuid;
 category uuid:=(a->>'category_id')::uuid;
 specialty uuid;
 member_id uuid;
 outside_member uuid;
 care_id uuid;
 member_event uuid;
 second_event uuid;
begin
 insert into public.staff(company_id,display_name) values(co,'Profissional fictício') returning id into member_id;
 insert into public.staff(company_id,display_name) values(co,'Outra unidade fictícia') returning id into outside_member;
 insert into public.staff_branches(company_id,branch_id,staff_id)
 values(co,unit_id,member_id),(co,(a->>'branch_id')::uuid,outside_member);
 insert into lc_private.health_staff_categories(company_id,staff_id,category_id)
 values(co,member_id,category),(co,outside_member,category);
 insert into lc_private.health_specialties(company_id,category_id,name)
 values(co,category,'Fictícia') returning id into specialty;
 insert into lc_private.health_staff_specialties(company_id,staff_id,category_id,specialty_id)
 values(co,member_id,category,specialty);

 begin
  perform pg_temp.team_event(a,'oncology_team_member_assigned',outside_member,category,null,null,null);
  raise exception 'another unit was accepted';
 exception when check_violation then
  if position('same-unit affiliation' in sqlerrm)=0 then raise; end if;
 end;
 begin
  perform pg_temp.team_event(a,'oncology_team_member_assigned',member_id,category,specialty,null,null);
  raise exception 'unverified specialty accepted';
 exception when check_violation then
  if position('verified assignment' in sqlerrm)=0 then raise; end if;
 end;
 update lc_private.health_staff_specialties set verification_status='verified',verified_at=clock_timestamp()
 where staff_id=member_id and specialty_id=specialty;
 insert into public.company_modules(company_id,module_code) values(co,'health_clinic') on conflict do nothing;
 insert into lc_private.clinical_care_assignments(company_id,branch_id,patient_id,staff_id,module_code,assigned_at)
 values(co,unit_id,(a->>'patient_id')::uuid,member_id,'health_clinic',statement_timestamp()) returning id into care_id;
 member_event:=pg_temp.team_event(a,'oncology_team_member_assigned',member_id,category,specialty,care_id,null);
 if not exists(select from lc_private.municipal_oncology_case_team_status v where v.assignment_event_id=member_event
   and v.staff_id=member_id and v.membership_status='assigned' and v.care_assignment_status='linked_current')
 then raise exception 'case team assignment missing'; end if;
 begin
  perform pg_temp.team_event(a,'oncology_team_member_assigned',member_id,category,null,null,null);
  raise exception 'duplicate assignment accepted';
 exception when check_violation then
  if position('already has an open assignment' in sqlerrm)=0 then raise; end if;
 end;

 begin
  perform pg_temp.team_event(b,'oncology_team_member_released',null,null,null,null,member_event);
  raise exception 'cross-company release accepted';
 exception when check_violation then
  if position('assignment in the same case' in sqlerrm)=0 then raise; end if;
 end;
 -- A revocation is dated at the action time; projection uses the next statement's timestamp.
 update lc_private.clinical_care_assignments set revoked_at=clock_timestamp() where id=care_id and revoked_at is null;
 update public.staff set active=false where id=member_id;
 if not exists(select from lc_private.municipal_oncology_case_team_status v where v.assignment_event_id=member_event
   and v.membership_status='professional_review_required')
 then raise exception 'inactive professional not flagged'; end if;

 perform pg_temp.team_event(a,'oncology_team_member_released',null,null,null,null,member_event);
 update public.staff set active=true where id=member_id;
 second_event:=pg_temp.team_event(a,'oncology_team_member_assigned',member_id,category,null,null,null);
 if not exists(select from lc_private.municipal_oncology_case_team_status v where v.assignment_event_id=member_event
   and v.membership_status='released')
  or not exists(select from lc_private.municipal_oncology_case_team_status v where v.assignment_event_id=second_event
   and v.membership_status='assigned' and v.care_assignment_status='not_linked')
 then raise exception 'history or reassignment incorrect'; end if;

 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,
  category_id,event_key,event_kind,event_at,recorded_at,notes)
 values(co,(a->>'oncology_case_id')::uuid,unit_id,(a->>'patient_id')::uuid,actor,category,
  gen_random_uuid(),'closure',clock_timestamp(),clock_timestamp(),'Fictício');
 if not exists(select from lc_private.municipal_oncology_case_team_status v where v.assignment_event_id=second_event
   and v.membership_status='case_closed')
 then raise exception 'closed case appeared active'; end if;
end
$$;

do $$
begin
 if not exists(select from lc_private.municipal_oncology_case_team_status
  where membership_status='released' and care_assignment_status='unavailable')
 then raise exception 'revoked access assignment not shown separately'; end if;
end
$$;
set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_case_team_status;
 raise exception 'authenticated unexpectedly read oncology teams';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_case_team_status) then raise exception 'fixtures survived rollback'; end if;
end
$$;
