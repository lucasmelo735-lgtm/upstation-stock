# UPStation Stock v0.4.0

Sistema interno de estoque da UPStation Games. Catálogo visual, retirada direta por técnico e OS, gaveteiros/caixas, saldos por localização. A versão online não utiliza dados demonstrativos nem base local.

## Acessos

- Técnico: catálogo, retiradas com OS (ou uso interno justificado), devolução limitada à própria OS, próprio histórico.
- Administrador: cadastro de componentes e fotos, contagem, entrada, perda, transferência, locais, funcionários, auditoria, importação e exportação.
- O administrador gera um convite individual de uso único (7 dias), vinculado ao e-mail e nome do funcionário. O link secreto é enviado manualmente, por exemplo por WhatsApp direto. O funcionário abre o link e escolhe a senha. A Edge Function cria a conta somente ao validar o convite, e uma trigger consome o convite e vincula a conta na mesma transação. Não há cadastro público. A posse do convite é a prova de autorização; **não é uma verificação independente do e-mail**. Não encaminhe o convite a terceiros. Não há envio automático de e-mails e a recuperação de senha esquecida exige administração; a senha pode ser alterada na área Conta enquanto autenticado.
- O primeiro administrador é convidado pelo responsável pela implantação, usando o procedimento a seguir. Nunca inclua e-mail real, senha ou token no GitHub.

## Banco de dados

Projeto Supabase dedicado, com tabelas no esquema privado `stock_private`, RLS habilitada, sem permissões diretas à aplicação. A API pública `stock_api` usa wrapper invoker que chama a rotina privada com validação de identidade, usuário ativo e papel em todas as chamadas. A API de convites só é executável pela credencial de servidor da Edge Function; o frontend utiliza exclusivamente a chave publishable. Operações têm identificador idempotente, bloqueio por componente e transação de saldo/histórico. A auditoria diferencia web, convite, manutenção pelo ChatGPT e SQL direto.

Para um projeto novo, executar as migrações em `supabase/migrations` em ordem (uma vez cada). Não aplicar as migrações antigas v0.3 a este esquema. Deploy da Edge Function `stock-register` sem verificação de JWT no gateway: a função autentica o convite secreto, de alta entropia, e usa a credencial administrativa apenas no servidor. O host de Pages é o único origin permitido no CORS. No painel Authentication > Sign In / Providers, desligue Allow new users to sign up. A API administrativa de convites continua funcionando. O gatilho vincula somente convites válidos; contas Auth sem vínculo não podem acessar nenhum dado do estoque, mesmo se a inscrição pública estiver habilitada no painel. O procedimento de recuperação (SMTP ou fluxo próprio) fica para versão posterior.

### Primeiro administrador / manutenção
Executar via SQL Editor ou conexão autorizada do ChatGPT com o projeto, substituindo o e-mail e nome pelos dados reais. O retorno contém o token privado; comunicar apenas ao destinatário, nunca enviar para o repositório.
```sql
select stock_private.agent(jsonb_build_object(
 'kind','invite','op',gen_random_uuid(),
 'email','admin@example.invalid','name','Administrador','role','admin'
));
```
Montar o link: URL do programa + `#convite=` + token. Não use conta genérica compartilhada. Para editar o estoque pelo ChatGPT, use `stock_private.agent` com as mesmas operações da aplicação, não edite saldos diretamente. Exemplo de leitura: `select stock_private.agent('{"kind":"snapshot"}'::jsonb);`.

## Organização

Gaveteiros G01, G02...; gavetas G01-001...; caixas C01...; todos cadastrados pelo administrador. Fasterr 38 é representação esquemática 32+4+2, confirme disposição física antes de etiquetar. O cadastro de peça tem part number, nome, categoria, condição, unidade, mínimo, compatibilidade, especificações, equivalentes e foto opcional. Um componente pode estar em vários locais. Um saldo desconhecido é distinto de zero; faça contagem inicial por localização antes de movimentar. A foto genérica por categoria é ilustrativa.

## Implantação

GitHub Pages: branch main, /(root). O site contém apenas o código, imagens ilustrativas, logo da UPStation e chave pública. O arquivo `src/config.js` aponta para o projeto dedicado. Não publique exportações nem credenciais secretas. A API de cadastro usa o domínio configurado na Edge Function. A publicação é estática, sem processo de compilação.

## Testes

`node tests/ui.test.js` verifica funções de busca, saldo, mapa, campos e escaping em DOM simulado. `tests/database.rollback.sql` executa fixtures fictícias e rollback no Supabase. Testar da conta real de administrador antes do inventário definitivo. A exportação JSON inclui dados privados e não é restauração automática; manter backups seguros fora do GitHub. Não há backup agendado, recuperação automática de senha, QR Code ou sincronização em tempo real (atualize o catálogo; as baixas em paralelo são validadas pelo servidor).
