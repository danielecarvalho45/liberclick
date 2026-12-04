create function lc_private.run_integrity_checks() returns void
language plpgsql security invoker set search_path='' as $$
declare total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
begin
 select count(*),count(*) filter(where not c.relrowsecurity),count(*) filter(where has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')),count(*) filter(where has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')),count(*) filter(where n.nspname='lc_private' and has_table_privilege('authenticated',c.oid,'SELECT')),count(*) filter(where not exists(select 1 from pg_catalog.pg_constraint k where k.conrelid=c.oid and k.contype='p'))
 into total_count,bad_rls,bad_anon,bad_write,bad_private,bad_pk from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and c.relkind in ('r','p');
 select count(*) into bad_functions from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace where n.nspname='lc_private' and has_function_privilege('anon',p.oid,'EXECUTE');
 select count(*) into bad_constraints from pg_catalog.pg_constraint k join pg_catalog.pg_class c on c.oid=k.conrelid join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and not k.convalidated;
 insert into public.integrity_check_results(check_code,result,summary) values
 ('rls_coverage',case when total_count>=100 and bad_rls=0 then 'passed' else 'failed' end,format('Tabelas: %s; sem RLS: %s; mínimo de referência: 100.',total_count,bad_rls)),
 ('access_privileges',case when total_count>=100 and bad_anon+bad_write+bad_private+bad_functions=0 then 'passed' else 'failed' end,format('Tabelas com acesso anônimo: %s; escrita direta authenticated: %s; leitura privada authenticated: %s; funções privadas executáveis por anon: %s.',bad_anon,bad_write,bad_private,bad_functions)),
 ('referential_integrity',case when total_count>=100 and bad_pk+bad_constraints=0 then 'passed' else 'failed' end,format('Tabelas sem PK: %s; restrições não validadas: %s. Inspeção de catálogo, não teste funcional.',bad_pk,bad_constraints));
end;
$$;
revoke all on function lc_private.run_integrity_checks() from public,anon,authenticated,service_role;
