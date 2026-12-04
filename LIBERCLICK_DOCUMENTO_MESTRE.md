# LIBERCLICK — Documento Mestre

Versão 0.1 — 04/12/2026

## Regra Suprema
A proteção, integridade e continuidade operacional do CAPO prevalecem sobre qualquer atividade LIBERCLICK. Proibido executar alterações em sistemas externos ou institucionais no escopo LIBERCLICK. Não copiar dados, credenciais, documentos assistenciais ou código sem titularidade e autorização verificadas.

## Identidade e propósito
LIBERCLICK Admin é o primeiro produto da plataforma modular de gestão empresarial. Tudo se resolve com um click. Inteligência para organizar. Tecnologia para simplificar. Inclusão para transformar. Liberdade para viver.

## Ambiente oficial
Repositório exclusivo: danielecarvalho45/liberclick, main. Supabase e Cloudflare exclusivos; identificação do banco deve ser confirmada com metadados e configuração local antes de qualquer escrita. Não registrar credenciais ou identificadores de infraestrutura externa neste repositório público. Nenhum deploy autorizado para outro ambiente.

## Metodologia
Investigação somente leitura, diagnóstico, desenho e registro de escopo, VERDE específico da fundadora, implementação e implantação delimitadas, testes positivos e negativos, evidências, teste operacional, homologação expressa e congelamento. Não reconstruir funcionalidades homologadas sem necessidade. Não contratar serviços pagos sem autorização. Chats CAPO e LIBERCLICK independentes; autorizações não transferíveis.

## Fundação planejada
Núcleo multiempresa e multifilial: empresas, unidades, departamentos, usuários, vínculos e permissões, módulos, identidade visual, auditoria. RLS e autorização no servidor desde a fundação; relacionamentos impedem cruzamento entre empresas. Dados fictícios exclusivamente em testes; homologação separada. Acessibilidade WCAG 2.2 AA como meta, personalização com contraste. Admin: clientes, serviços, recursos, agenda, filas, faltosos, resgate, solicitações, comunicação e relatórios. Integrações futuras somente após validação e autorização.

## Registro de implantação 04/12/2026
VERDE da fundadora para início da fundação tecnológica pelo chat, sem despesas não autorizadas e com proteção absoluta do CAPO. Repositório criado pela fundadora, visibilidade pública por decisão dela, main e permissões de acesso confirmadas. Projeto de banco independente criado pela fundadora; acesso do conector ainda negado. Nenhuma migração, transferência de código, dado real ou implantação Cloudflare executada. Auditoria integral de dependências, titularidade e segurança ainda pendente. Não presumir homologação.

## Bloco 01 — Fundação multiempresa — 04/12/2026
VERDE específico recebido. Conector LIBERCLICK confirmado ativo; inventário inicial sem tabelas públicas nem migrações. Escopo: empresas, filiais, departamentos, perfis pessoais, funções, permissões, vínculos por empresa e filial, catálogo e ativação de módulos, identidade visual, auditoria. Identificadores UUID, chaves compostas para integridade entre empresas, RLS, privilégios mínimos, escrita administrativa apenas por backend confiável até a implementação do fluxo de autorização. Homologação separada por ambientes futuros, sem dados reais; testes de banco transacionais com rollback. Não inclui frontend, deploy, cadastro real, módulos operacionais ou acesso CAPO. Estado: autorizado, execução e verificação pendentes.

### Resultado técnico do bloco 01
Migração 20261204215152_liberclick_multiempresa_foundation aplicada exclusivamente ao LIBERCLICK-CORE. SQL versionado em database/foundation/001_multiempresa.sql (commit 62318b0a80d52914d3a5e354d315118c3b64c078). 13 tabelas com RLS ativa; leitura anônima e inserção autenticada direta vedadas em todas. Teste transacional com duas empresas fictícias, três filiais e dois usuários: leitura da própria empresa, filial e perfil permitida; cruzamento de empresa/filial por FK e inserção direta pelo cliente impedidos. Rollback executado. Advisor de segurança: cinco avisos INFO de RLS sem políticas, intencionais para tabelas administrativas bloqueadas (audit_events, modules, permissions, role_permissions, roles). Nenhum WARN/ERROR retornado nessa consulta. Catálogo inicial: admin, finance, pos, hr, logistics. Pendências: fluxo confiável de administração e autorização efetiva por permissão, auditoria automática, ambiente de homologação independente, autenticação ponta a ponta e homologação operacional. Não há frontend nem dados reais; não houve intervenção no CAPO ou contratação paga. Estado: fundação estrutural implantada, testes SQL iniciais aprovados, homologação operacional pendente.

## Pendência de projeto — Central de Manutenção / Homologação Direcionada por Ação (HDA) — 04/12/2026
Por solicitação da fundadora, guardar a proposta para discussão futura, sem aprovar implementação. A Central de Comando exclusiva da proprietária terá proposta de fluxo de manutenção com relato, investigação, diagnóstico, escopo, VERDE, correção em homologação, teste técnico, teste operacional, autorização de publicação, validação do cliente e encerramento auditado. A HDA deve filtrar por chamado, empresa, filial, módulo, perfil, funcionalidade e ação afetada, abrindo diretamente a tela de teste correspondente. Reproduzir versão, permissões e configurações relevantes em ambiente isolado, com dados fictícios; não exigir login do cliente nem copiar dados reais. Permitir testar a ação, aprovar/reprovar, registrar evidências e executar testes de regressão relacionados antes de liberar produção. Caso não reproduzível, discutir suporte assistido e acesso excepcional autorizado, temporário e auditado. Exemplo: chamado de reagendamento de cliente direciona para simulação da agenda e continuidade semanal no mesmo horário. Detalhes da arquitetura, isolamento, integrações, autorização de publicação e interface permanecem abertos. Status: proposta arquivada para discussão futura; nenhuma implementação autorizada, nenhuma alteração no banco ou no CAPO.
