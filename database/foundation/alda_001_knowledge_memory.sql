-- Alda: versioned institutional knowledge and explicit memory; owner only.
create table public.alda_knowledge_versions (
 id uuid primary key default gen_random_uuid(),
 topic text not null check (topic ~ '^[a-z0-9_-]{1,80}$'),
 version integer not null check (version > 0),
 terms text[] not null check (cardinality(terms) between 1 and 30),
 answer text not null check (length(btrim(answer)) between 1 and 12000),
 source text not null check (length(btrim(source)) between 1 and 500),
 author_id uuid references public.profiles(user_id),
 created_at timestamptz not null default now(),
 unique(topic,version)
);
create table public.alda_memory_entries (
 id uuid primary key default gen_random_uuid(),
 author_id uuid not null default auth.uid() references public.profiles(user_id),
 note text not null check (length(btrim(note)) between 1 and 500),
 created_at timestamptz not null default now()
);
alter table public.alda_knowledge_versions enable row level security;
alter table public.alda_memory_entries enable row level security;
revoke all on public.alda_knowledge_versions, public.alda_memory_entries from public, anon, authenticated;
grant select on public.alda_knowledge_versions, public.alda_memory_entries to authenticated;
create policy alda_knowledge_owner_read on public.alda_knowledge_versions for select to authenticated using ((select lc_private.is_platform_owner()));
create policy alda_memory_owner_read on public.alda_memory_entries for select to authenticated using ((select lc_private.is_platform_owner()) and author_id=(select auth.uid()));
-- Explicit owner-authorized insert through restricted RPC; no direct table writes.
create function lc_private.alda_remember(p_note text) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if not lc_private.is_platform_owner() then raise exception 'forbidden' using errcode='42501'; end if;
 insert into public.alda_memory_entries(author_id,note) values(auth.uid(),btrim(p_note)) returning id into v_id;
 return v_id;
end; $$;
revoke all on function lc_private.alda_remember(text) from public,anon,authenticated;
grant execute on function lc_private.alda_remember(text) to authenticated;
create function public.alda_remember(p_note text) returns uuid language sql security invoker set search_path='' as $$ select lc_private.alda_remember(p_note) $$;
revoke all on function public.alda_remember(text) from public,anon,authenticated;
grant execute on function public.alda_remember(text) to authenticated;
create index alda_memory_author_created_idx on public.alda_memory_entries(author_id,created_at desc);
insert into public.alda_knowledge_versions(topic,version,terms,answer,source) values
('filosofia',1,array['filosofia','missao','proposito','slogan','lema','valores'],'LIBERCLICK Admin é o primeiro produto da plataforma modular de gestão empresarial. Tudo se resolve com um click. Inteligência para organizar. Tecnologia para simplificar. Inclusão para transformar. Liberdade para viver.','Documento Mestre — Identidade e propósito — versão inicial, origem git 346e2bc3'),
('arquitetura',1,array['arquitetura','estrutura','construcao','tecnologia','banco de dados'],'Plataforma única, modular, integrada, escalável e personalizável; núcleo multiempresa e multifilial, autorização no servidor, RLS e auditoria.','Documento Mestre — regras 1–10 e Fundação planejada — versão inicial, origem git 346e2bc3'),
('seguranca',1,array['seguranca','privacidade','permissoes','isolamento'],'Isolamento entre empresas e unidades, privilégios mínimos, proteção de dados e rastreabilidade. A Central exige autorização da proprietária.','Documento Mestre — regras 34–44 — versão inicial, origem git 346e2bc3'),
('contador',1,array['contador','contabilidade'],'O contador terá acesso individual restrito à contabilidade da própria LIBERCLICK, sem movimentar dinheiro nem acessar operações dos contratantes. A integração do contador ainda não está disponível.','Documento Mestre — Central de Gestão da Proprietária — versão inicial, origem git 346e2bc3'),
('novo_modulo',1,array['novo modulo','ampliacao','reducao','modularidade'],'A ampliação e redução contratual reutilizam os cadastros existentes, respeitam a vigência e preservam o histórico.','Documento Mestre — regras 1–10 e 38–39 — versão inicial, origem git 346e2bc3'),
('custos',1,array['custos','despesas','investimentos'],'Despesas e contratação de serviços pagos exigem autorização da proprietária.','Documento Mestre — regras 80–86 — versão inicial, origem git 346e2bc3'),
('homologacao',1,array['homologacao','implantacao','testes'],'As funcionalidades devem ser tecnicamente testadas antes da publicação. A homologação definitiva é reservada à proprietária; commit não equivale a publicação.','AGENTS.md e Documento Mestre — regras 56–69, 94 — versão inicial, origem git 346e2bc3');
