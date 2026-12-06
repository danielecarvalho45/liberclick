\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.navigation_event(f jsonb,k text,m int,extra jsonb default '{}')
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.municipal_oncology_case_events
  (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
   clinical_entry_id,suspicion_origin,deadline_rule_id,deadline_anchor_id,navigator_staff_id,
   navigation_assignment_id,navigation_task_id,navigation_source_id,navigation_task_label,
   navigation_target_on,navigation_contact_outcome)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),k,
  (f->>'t')::timestamptz+make_interval(mins=>m),'Fictício',clinical_entry_id,suspicion_origin,
  deadline_rule_id,deadline_anchor_id,navigator_staff_id,navigation_assignment_id,navigation_task_id,
  navigation_source_id,navigation_task_label,navigation_target_on,navigation_contact_outcome
 from jsonb_populate_record(null::lc_private.municipal_oncology_case_events,
  jsonb_build_object('company_id',f->'company_id','case_id',f->'oncology_case_id','branch_id',f->'sister',
   'patient_id',f->'patient_id','staff_id',f->'staff_id','category_id',f->'category_id')||extra)
 returning id into result;
 return result;
end
$$;

create function pg_temp.reject_navigation(f jsonb,k text,m int,p jsonb,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.navigation_event(f,k,m,p);
 raise exception 'unexpected acceptance: %',k;
exception when check_violation or unique_violation or foreign_key_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=(select fixture from screening_fixtures where label='A');
 b jsonb:=(select fixture from screening_fixtures where label='B');
 co uuid:=(a->>'company_id')::uuid; branch uuid:=(a->>'sister')::uuid;
 patient uuid:=(a->>'patient_id')::uuid; staff uuid:=(a->>'staff_id')::uuid;
 category uuid:=(a->>'category_id')::uuid;
 t timestamptz:=(a->>'t')::timestamptz;
 t_day date:=(t at time zone 'America/Sao_Paulo')::date;
 note_id uuid; suspicion uuid; rule_id uuid; deadline uuid; navigator_two uuid; outside_navigator uuid;
 initial_assignment uuid; second_assignment uuid; release_event uuid; renewed uuid;
 task uuid; cancelled_task uuid; unresolved_task uuid; other_note uuid; other_assignment uuid; other_task uuid;
 task_payload jsonb;
begin
 perform pg_temp.navigation_event(a,'navigation_contact',10);
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,category_id,
  entry_type,clinical_at,body)
 select co,branch,patient,id,staff,category,'progress',t,'Fictício'
 from lc_private.clinical_records where patient_id=patient returning id into note_id;
 suspicion:=pg_temp.navigation_event(a,'suspicion_recorded',12,jsonb_build_object(
  'clinical_entry_id',note_id,'suspicion_origin','clinical'));
 insert into lc_private.municipal_oncology_deadline_rules
  (company_id,milestone_kind,effective_from,calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
 values(co,'diagnostic_workup',t_day-3,3,'America/Sao_Paulo','diagnosis_confirmed','Fictícia','Fictícia')
 returning id into rule_id;
 deadline:=pg_temp.navigation_event(a,'deadline_opened',13,jsonb_build_object(
  'deadline_rule_id',rule_id,'deadline_anchor_id',suspicion));

 insert into public.staff(company_id,display_name) values(co,'Navegador fictício') returning id into navigator_two;
 insert into public.staff(company_id,display_name) values(co,'Outro fictício') returning id into outside_navigator;
 insert into public.staff_branches(company_id,branch_id,staff_id)
 values(co,branch,navigator_two),(co,(a->>'branch_id')::uuid,outside_navigator);
 insert into lc_private.health_staff_categories(company_id,staff_id,category_id) values(co,navigator_two,category);

 perform pg_temp.reject_navigation(a,'navigation_assignment',14,jsonb_build_object(
  'navigator_staff_id',outside_navigator),'active navigator in the same unit');
 perform pg_temp.reject_navigation(a,'navigation_assignment',14,jsonb_build_object(
  'navigator_staff_id',b->'staff_id'),'active navigator in the same unit');
 initial_assignment:=pg_temp.navigation_event(a,'navigation_assignment',14,jsonb_build_object('navigator_staff_id',staff));
 perform pg_temp.reject_navigation(a,'navigation_assignment',14,jsonb_build_object('navigator_staff_id',staff),
  'requires the latest assignment state');
 perform pg_temp.navigation_event(a,'navigation_contact',15,jsonb_build_object(
  'navigation_assignment_id',initial_assignment,'navigation_contact_outcome','not_reached'));
 task_payload:=jsonb_build_object('navigation_assignment_id',initial_assignment,'navigation_task_label','Acompanhar prazo fictício',
  'navigation_source_id',deadline);
 perform pg_temp.reject_navigation(a,'navigation_task_opened',15,task_payload||jsonb_build_object(
  'navigation_target_on',t_day+2),'duplicated deadline date');
 perform pg_temp.reject_navigation(a,'navigation_task_opened',15,task_payload||jsonb_build_object(
  'navigation_source_id',null,'navigation_target_on',t_day-2),'target precedes');
 task:=pg_temp.navigation_event(a,'navigation_task_opened',16,task_payload);
 if not exists(select from lc_private.municipal_oncology_navigation_tasks where id=task
   and target_on=(select deadline_due_on from lc_private.municipal_oncology_case_events where id=deadline)
   and current_navigator_staff_id=staff and status='open') then
  raise exception 'wrong starting navigation task projection';
 end if;

 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,category_id,
  entry_type,clinical_at,body)
 select r.company_id,(b->>'sister')::uuid,r.patient_id,r.id,(b->>'staff_id')::uuid,(b->>'category_id')::uuid,'progress',t,'Fictício'
 from lc_private.clinical_records r where r.patient_id=(b->>'patient_id')::uuid returning id into other_note;
 perform pg_temp.navigation_event(b,'suspicion_recorded',13,jsonb_build_object(
  'clinical_entry_id',other_note,'suspicion_origin','clinical'));
 other_assignment:=pg_temp.navigation_event(b,'navigation_assignment',14,jsonb_build_object('navigator_staff_id',b->'staff_id'));
 other_task:=pg_temp.navigation_event(b,'navigation_task_opened',16,jsonb_build_object(
  'navigation_assignment_id',other_assignment,'navigation_task_label','Fictícia'));
 perform pg_temp.reject_navigation(a,'navigation_task_resolved',17,jsonb_build_object(
  'navigation_assignment_id',initial_assignment,'navigation_task_id',other_task),'invalid navigation task');

 second_assignment:=pg_temp.navigation_event(a,'navigation_assignment',18,jsonb_build_object(
  'navigation_assignment_id',initial_assignment,'navigator_staff_id',navigator_two));
 if not exists(select from lc_private.municipal_oncology_navigation_tasks where id=task
   and current_navigator_staff_id=navigator_two and status='open') then
  raise exception 'handoff did not preserve the open task';
 end if;
 perform pg_temp.reject_navigation(a,'navigation_contact',19,jsonb_build_object(
  'navigation_assignment_id',initial_assignment,'navigation_contact_outcome','reached'),'requires the latest assignment state');
 perform pg_temp.reject_navigation(a,'navigation_contact',19,jsonb_build_object(
  'navigation_assignment_id',second_assignment,'navigation_contact_outcome','reached'),'only the assigned navigator');
 perform pg_temp.navigation_event(a,'navigation_contact',19,jsonb_build_object(
  'navigation_assignment_id',second_assignment,'navigation_contact_outcome','reached','staff_id',navigator_two));
 perform pg_temp.navigation_event(a,'navigation_task_resolved',20,jsonb_build_object(
  'navigation_assignment_id',second_assignment,'navigation_task_id',task,'staff_id',navigator_two));
 perform pg_temp.reject_navigation(a,'navigation_task_cancelled',20,jsonb_build_object(
  'navigation_assignment_id',second_assignment,'navigation_task_id',task,'staff_id',navigator_two),'oncology_navigation_task_terminal_idx');

 release_event:=pg_temp.navigation_event(a,'navigation_release',21,jsonb_build_object('navigation_assignment_id',second_assignment));
 perform pg_temp.reject_navigation(a,'navigation_task_opened',22,jsonb_build_object(
  'navigation_assignment_id',release_event,'navigation_task_label','Fictícia'),'requires an active assignment');
 renewed:=pg_temp.navigation_event(a,'navigation_assignment',22,jsonb_build_object(
  'navigation_assignment_id',release_event,'navigator_staff_id',staff));
 cancelled_task:=pg_temp.navigation_event(a,'navigation_task_opened',23,jsonb_build_object(
  'navigation_assignment_id',renewed,'navigation_task_label','Fictícia'));
 perform pg_temp.navigation_event(a,'navigation_task_cancelled',24,jsonb_build_object(
  'navigation_assignment_id',renewed,'navigation_task_id',cancelled_task));
 unresolved_task:=pg_temp.navigation_event(a,'navigation_task_opened',25,jsonb_build_object(
  'navigation_assignment_id',renewed,'navigation_task_label','Fictícia sem desfecho'));
 perform pg_temp.navigation_event(a,'closure',26);
 if not exists(select from lc_private.municipal_oncology_navigation_tasks where id=unresolved_task
   and status='case_closed_pending' and current_navigator_staff_id is null)
  or not exists(select from lc_private.municipal_oncology_navigation_tasks where id=task and status='resolved')
  or not exists(select from lc_private.municipal_oncology_navigation_tasks where id=cancelled_task and status='cancelled')
 then raise exception 'task tracking states were not preserved'; end if;
 perform pg_temp.reject_navigation(a,'navigation_contact',27,jsonb_build_object(
  'navigation_assignment_id',renewed,'navigation_contact_outcome','declined'),'invalid oncology chronology');
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_navigation_tasks;
 raise exception 'authenticated unexpectedly read navigation';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
begin
 if exists(select from public.companies where name in ('Empresa ficticia A','Empresa ficticia B')) then
  raise exception 'fixtures survived rollback';
 end if;
end
$$;
