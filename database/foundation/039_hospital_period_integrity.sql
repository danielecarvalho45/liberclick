create extension if not exists btree_gist with schema extensions;
set local search_path=pg_catalog,extensions,public;
alter table lc_private.hospital_admissions add constraint hospital_admission_period_exclusion exclude using gist (company_id with =,patient_id with =,tstzrange(admitted_at,ended_at,'[)') with &&);
alter table lc_private.hospital_bed_stays add constraint hospital_bed_period_exclusion exclude using gist (bed_id with =,tstzrange(started_at,ended_at,'[)') with &&);
alter table lc_private.hospital_bed_stays add constraint hospital_stay_period_exclusion exclude using gist (admission_id with =,tstzrange(started_at,ended_at,'[)') with &&);
create function lc_private.check_hospital_stay_period() returns trigger language plpgsql security invoker set search_path='' as $$
declare a lc_private.hospital_admissions%rowtype;
begin
 select * into strict a from lc_private.hospital_admissions where company_id=new.company_id and branch_id=new.branch_id and patient_id=new.patient_id and id=new.admission_id for share;
 if new.started_at<a.admitted_at or (a.ended_at is not null and (new.ended_at is null or new.ended_at>a.ended_at)) then raise exception 'stay outside admission' using errcode='23514'; end if;
 return new;
end $$;
create trigger check_hospital_stay_period before insert or update on lc_private.hospital_bed_stays for each row execute function lc_private.check_hospital_stay_period();
create function lc_private.protect_hospital_admission_period() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if exists(select 1 from lc_private.hospital_bed_stays s where s.admission_id=old.id and (s.started_at<new.admitted_at or (new.ended_at is not null and (s.ended_at is null or s.ended_at>new.ended_at)))) then raise exception 'admission period incompatible with stay' using errcode='23514'; end if;
 if exists(select 1 from lc_private.hospital_discharges d where d.admission_id=old.id and (new.ended_at is distinct from d.discharged_at or new.admitted_at>d.discharged_at)) then raise exception 'admission period incompatible with discharge' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_hospital_admission_period before update of admitted_at,ended_at on lc_private.hospital_admissions for each row execute function lc_private.protect_hospital_admission_period();
create function lc_private.check_hospital_discharge_period() returns trigger language plpgsql security invoker set search_path='' as $$
declare a lc_private.hospital_admissions%rowtype;
begin
 select * into strict a from lc_private.hospital_admissions where company_id=new.company_id and branch_id=new.branch_id and patient_id=new.patient_id and id=new.admission_id for share;
 if a.ended_at is distinct from new.discharged_at or new.discharged_at<a.admitted_at then raise exception 'discharge must match closed admission' using errcode='23514'; end if;
 return new;
end $$;
create trigger check_hospital_discharge_period before insert or update on lc_private.hospital_discharges for each row execute function lc_private.check_hospital_discharge_period();
revoke all on function lc_private.check_hospital_stay_period() from public,anon,authenticated,service_role;
revoke all on function lc_private.protect_hospital_admission_period() from public,anon,authenticated,service_role;
revoke all on function lc_private.check_hospital_discharge_period() from public,anon,authenticated,service_role;
