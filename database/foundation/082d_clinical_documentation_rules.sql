-- 082d: shared clinical documentation controls, with the record entry as reference.
-- Exception review documents a decision; it never grants access.
alter table lc_private.clinical_exception_requests
 add column documentation_action text check(documentation_action in ('late_entry','correction')),
 add column reviewed_by_staff_id uuid,
 add column reviewed_at timestamptz,
 add column review_reference text,
 add column revoked_by_staff_id uuid,
 add column revoked_at timestamptz,
 add column revocation_reference text,
 drop constraint clinical_exception_requests_status_check,
 add constraint clinical_exception_status_check
   check(status in ('requested','denied','cancelled','expired','approved')),
 add constraint clinical_exception_reviewer_scope_fk
   foreign key(company_id,branch_id,reviewed_by_staff_id)
   references public.staff_branches(company_id,branch_id,staff_id),
 add constraint clinical_exception_revoker_scope_fk
   foreign key(company_id,branch_id,revoked_by_staff_id)
   references public.staff_branches(company_id,branch_id,staff_id),
 add constraint clinical_exception_review_check check (
   (num_nonnulls(reviewed_by_staff_id,reviewed_at,review_reference)=0
     and status<>'approved')
   or (num_nonnulls(reviewed_by_staff_id,reviewed_at,review_reference)=3
     and documentation_action is not null and reviewed_by_staff_id<>staff_id
     and status in ('approved','denied','cancelled')
     and reviewed_at>=requested_at and reviewed_at<expires_at
     and length(btrim(review_reference))>0)
 ),
 add constraint clinical_exception_revocation_check check (
   (num_nonnulls(revoked_by_staff_id,revoked_at,revocation_reference)=0
     and (reviewed_at is null or status<>'cancelled'))
   or (num_nonnulls(revoked_by_staff_id,revoked_at,revocation_reference)=3
     and status='cancelled' and reviewed_at is not null
     and revoked_by_staff_id<>staff_id and revoked_at>=reviewed_at
     and length(btrim(revocation_reference))>0)
 );
create index clinical_exception_reviewer_scope_idx
 on lc_private.clinical_exception_requests(company_id,branch_id,reviewed_by_staff_id)
 where reviewed_by_staff_id is not null;
create index clinical_exception_revoker_scope_idx
 on lc_private.clinical_exception_requests(company_id,branch_id,revoked_by_staff_id)
 where revoked_by_staff_id is not null;

alter table lc_private.clinical_record_entries
 add column late_entry_reason text,
 add column documentation_exception_id uuid,
 add constraint clinical_entry_late_reason_check check (
   late_entry_reason is null or (length(btrim(late_entry_reason))>0 and clinical_at<recorded_at)
 ),
 add constraint clinical_entry_exception_scope_fk
  foreign key(company_id,branch_id,patient_id,author_staff_id,documentation_exception_id)
  references lc_private.clinical_exception_requests(company_id,branch_id,patient_id,staff_id,id);
create index clinical_entry_exception_scope_idx
 on lc_private.clinical_record_entries(company_id,branch_id,patient_id,author_staff_id,documentation_exception_id)
 where documentation_exception_id is not null;

create function lc_private.clinical_documentation_actor_active(p_company uuid,p_branch uuid,p_staff uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select exists (
  select from public.staff_branches m join public.staff s on (s.company_id,s.id)=(m.company_id,m.staff_id)
  join public.branches b on (b.company_id,b.id)=(m.company_id,m.branch_id)
  join public.companies c on c.id=b.company_id
  where (m.company_id,m.branch_id,m.staff_id)=(p_company,p_branch,p_staff)
    and m.active and s.active and b.active and c.active
 )
$$;

create function lc_private.guard_clinical_documentation_review()
returns trigger language plpgsql security invoker set search_path='' as $$
declare reviewer uuid; event_at timestamptz;
begin
 if tg_op='DELETE' then
  if old.documentation_action is null then return old; end if;
  raise exception 'documentation request history cannot be deleted' using errcode='23514';
 end if;
 if tg_op='INSERT' then
  if new.documentation_action is null then return new; end if;
  if new.status<>'requested' or num_nonnulls(new.reviewed_by_staff_id,new.reviewed_at,new.review_reference,
     new.revoked_by_staff_id,new.revoked_at,new.revocation_reference)<>0 then
   raise exception 'documentation request must be opened before review' using errcode='23514';
  end if;
  new.requested_at:=clock_timestamp();
  return new;
 end if;
 if old.documentation_action is null and new.documentation_action is null then return new; end if;
 if (to_jsonb(new)-array['status','reviewed_by_staff_id','reviewed_at','review_reference',
                         'revoked_by_staff_id','revoked_at','revocation_reference'])
    is distinct from
    (to_jsonb(old)-array['status','reviewed_by_staff_id','reviewed_at','review_reference',
                         'revoked_by_staff_id','revoked_at','revocation_reference']) then
  raise exception 'documentation request scope is immutable' using errcode='23514';
 end if;
 event_at:=clock_timestamp();
 if old.status='requested' and new.status in ('approved','denied') then
  reviewer:=new.reviewed_by_staff_id;
  new.reviewed_at:=event_at;
 elsif old.status='approved' and new.status='cancelled' then
  if (new.reviewed_by_staff_id,new.reviewed_at,new.review_reference) is distinct from
     (old.reviewed_by_staff_id,old.reviewed_at,old.review_reference) then
   raise exception 'documentation review is immutable' using errcode='23514';
  end if;
  reviewer:=new.revoked_by_staff_id;
  new.revoked_at:=event_at;
 else
  raise exception 'invalid documentation review transition' using errcode='23514';
 end if;
 if reviewer is null or reviewer=new.staff_id
   or not lc_private.clinical_documentation_actor_active(new.company_id,new.branch_id,reviewer) then
  raise exception 'independent active reviewer in the same unit required' using errcode='23514';
 end if;
 return new;
end
$$;
create trigger clinical_documentation_review_guard before insert or update or delete
 on lc_private.clinical_exception_requests for each row
 execute function lc_private.guard_clinical_documentation_review();

create or replace function lc_private.guard_clinical_record_entry()
returns trigger language plpgsql set search_path='' as $$
declare request lc_private.clinical_exception_requests%rowtype; action text;
begin
 if tg_op<>'INSERT' then
  raise exception 'Finalized clinical entry is immutable' using errcode='23514';
 end if;
 new.recorded_at:=clock_timestamp();
 if new.clinical_at>new.recorded_at then
  raise exception 'Clinical event cannot be in future' using errcode='23514';
 end if;
 if new.previous_entry_id is not null and not exists (
  select from lc_private.clinical_record_entries e
  where (e.id,e.company_id,e.branch_id,e.patient_id,e.record_id)=
        (new.previous_entry_id,new.company_id,new.branch_id,new.patient_id,new.record_id)
    and e.recorded_at<=new.recorded_at
 ) then raise exception 'Previous entry must already exist in the same unit' using errcode='23514'; end if;

 if new.documentation_exception_id is not null then
  action:=case when new.previous_entry_id is not null then 'correction'
               when new.late_entry_reason is not null then 'late_entry' end;
  select * into request from lc_private.clinical_exception_requests r
  where (r.id,r.company_id,r.branch_id,r.patient_id,r.staff_id)=
        (new.documentation_exception_id,new.company_id,new.branch_id,new.patient_id,new.author_staff_id)
  for share;
  -- The lock orders a linked entry against concurrent revocation.
  new.recorded_at:=clock_timestamp();
  if action is null or request.id is null or request.status<>'approved'
     or request.documentation_action is distinct from action
     or request.reviewed_at>new.recorded_at or request.expires_at<=new.recorded_at then
   raise exception 'documentation exception is unavailable for this entry' using errcode='23514';
  end if;
 end if;
 return new;
end
$$;

revoke all on function lc_private.clinical_documentation_actor_active(uuid,uuid,uuid),
 lc_private.guard_clinical_documentation_review(),lc_private.guard_clinical_record_entry()
 from public,anon,authenticated,service_role;
