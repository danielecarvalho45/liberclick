alter table lc_private.clinical_records add constraint clinical_records_patient_identity unique(company_id,patient_id,id);
create table lc_private.clinical_record_entries (
 id uuid primary key default gen_random_uuid(),
 company_id uuid not null,
 branch_id uuid not null,
 patient_id uuid not null,
 record_id uuid not null,
 author_staff_id uuid not null,
 category_id uuid not null,
 entry_type text not null check(entry_type in ('anamnesis','history','allergy','condition','progress','conduct','document')),
 confidentiality text not null default 'restricted' check(confidentiality in ('care_team','restricted')),
 clinical_at timestamptz not null,
 recorded_at timestamptz not null default now(),
 body text not null check(length(trim(body))>0),
 previous_entry_id uuid,
 correction_reason text,
 unique(company_id,patient_id,record_id,author_staff_id,category_id,entry_type,confidentiality,id),
 foreign key(company_id,patient_id,record_id) references lc_private.clinical_records(company_id,patient_id,id),
 foreign key(company_id,branch_id,patient_id) references lc_private.clinical_patient_branches(company_id,branch_id,patient_id),
 foreign key(company_id,branch_id,author_staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,author_staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 foreign key(company_id,patient_id,record_id,author_staff_id,category_id,entry_type,confidentiality,previous_entry_id) references lc_private.clinical_record_entries(company_id,patient_id,record_id,author_staff_id,category_id,entry_type,confidentiality,id),
 unique(previous_entry_id),
 check(previous_entry_id is null or previous_entry_id<>id),
 check((previous_entry_id is null and correction_reason is null) or (previous_entry_id is not null and correction_reason is not null and length(trim(correction_reason))>0))
);
create index clinical_record_entries_record_idx on lc_private.clinical_record_entries(company_id,patient_id,record_id,recorded_at);
create index clinical_record_entries_branch_patient_idx on lc_private.clinical_record_entries(company_id,branch_id,patient_id);
create index clinical_record_entries_author_branch_idx on lc_private.clinical_record_entries(company_id,branch_id,author_staff_id);
create index clinical_record_entries_author_category_idx on lc_private.clinical_record_entries(company_id,author_staff_id,category_id);
create function lc_private.guard_clinical_record_entry() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op<>'INSERT' then raise exception 'Finalized clinical entry is immutable' using errcode='23514'; end if;
 new.recorded_at=clock_timestamp();
 if new.clinical_at>new.recorded_at then raise exception 'Clinical event cannot be in future' using errcode='23514'; end if;
 if new.previous_entry_id is not null and not exists(select 1 from lc_private.clinical_record_entries e where e.id=new.previous_entry_id and e.recorded_at<=new.recorded_at) then raise exception 'Previous entry must already exist' using errcode='23514'; end if;
 return new;
end;
$$;
revoke all on function lc_private.guard_clinical_record_entry() from public,anon,authenticated,service_role;
create trigger guard_clinical_record_entry before insert or update or delete on lc_private.clinical_record_entries for each row execute function lc_private.guard_clinical_record_entry();
alter table lc_private.clinical_record_entries enable row level security;
revoke all on lc_private.clinical_record_entries from public,anon,authenticated,service_role;
