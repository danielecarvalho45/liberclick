-- Admin 02: expose existing commercial operations without duplicating licensing.
create function public.admin_register_contract(p_company uuid,p_contract_number text,p_plan uuid,p_starts_on date,p_ends_on date,p_monthly_amount_cents bigint,p_billing_day smallint,p_agreement_ref text,p_selection jsonb)
returns uuid language sql security invoker set search_path='' as $$
 select lc_private.register_active_contract(p_company,p_contract_number,p_plan,p_starts_on,p_ends_on,p_monthly_amount_cents,p_billing_day,p_agreement_ref,p_selection)
$$;
create function public.admin_publish_license(p_company uuid,p_contract uuid,p_effective_on date,p_agreement_ref text,p_selection jsonb,p_expected_revision uuid)
returns uuid language sql security invoker set search_path='' as $$
 select lc_private.publish_contract_license(p_company,p_contract,p_effective_on,p_agreement_ref,p_selection,p_expected_revision)
$$;
revoke all on function public.admin_register_contract(uuid,text,uuid,date,date,bigint,smallint,text,jsonb) from public,anon,authenticated,service_role;
revoke all on function public.admin_publish_license(uuid,uuid,date,text,jsonb,uuid) from public,anon,authenticated,service_role;
grant execute on function public.admin_register_contract(uuid,text,uuid,date,date,bigint,smallint,text,jsonb) to authenticated;
grant execute on function public.admin_publish_license(uuid,uuid,date,text,jsonb,uuid) to authenticated;
