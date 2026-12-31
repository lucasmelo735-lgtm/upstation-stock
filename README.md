# UPStation Stock v0.3.0

Controle de componentes e insumos da assistência. Catálogo de miniaturas, pesquisa rápida e retirada direta, sem cesta. A base demonstrativa é fictícia e separada dos dados reais.

## Experimentar

Abra `index.html` ou sirva a pasta com `python3 -m http.server 8000`. A versão independente também pode ser gerada com `python3 build.py --standalone` (arquivo em `dist/`). O ambiente demonstrativo não requer login e não acessa dados reais.

## Operação

1. Pesquise nome, part number, categoria, compatibilidade ou gaveta.
2. Clique em qualquer ponto da ficha. A janela mostra miniatura, saldo e endereço da gaveta no segundo andar, com destaque no mapa do organizador.
3. Ajuste a quantidade com +/− ou digitando. Informe a OS; para uso interno sem OS, informe o motivo.
4. Confirme. O saldo baixa e o técnico responsável é identificado pela conta autenticada, não por uma seleção manual.
5. Consulte o histórico. Uma devolução deve ser vinculada à OS e limitada à quantidade anteriormente retirada pelo mesmo técnico.

O administrador pode cadastrar itens, fazer contagem, entrada, perda, transferência, ajustar devolução, gerar etiquetas e administrar acessos e gavetas. O layout Fasterr possui 38 posições (32 pequenas, 4 médias e 2 grandes); outros formatos podem usar numeração genérica. Confirme as posições físicas antes de etiquetar. O estoque de cada loja é separado.

As miniaturas iniciais são ilustrativas por categoria, não fotos de part numbers. Fotos específicas podem ser cadastradas pelo administrador. A contagem inicial pode usar os modelos CSV/JSON incluídos; nenhum estoque real foi publicado.

## Configuração online

1. Crie um projeto dedicado no Supabase. No SQL Editor execute em ordem `supabase/001_stock.sql`, `supabase/003_catalogo_e_retiradas.sql` e `supabase/004_login_individual_e_gavetas.sql` (somente as migrações ainda não executadas). O arquivo 002 é apenas um exemplo de bootstrap, não uma migração.
2. Em Authentication, desative inscrições públicas e crie/convide os usuários individualmente. Execute a instrução em `002_bootstrap.example.sql` com o UUID da sua conta administrativa. Após o bootstrap, o administrador pode autorizar outros usuários existentes por e-mail, por loja.
3. Preencha a URL do projeto e a chave pública publishable/anon em `src/config.js`. Nunca publique secret/service_role, senhas, arquivos de inventário, OS ou chaves de administração. Pode testar uma conexão sem alterar a configuração pública pelo programa.
4. No GitHub, habilite Settings > Pages > Deploy from a branch > main > /(root). O index já está pronto para hospedagem estática. Quando a configuração pública estiver preenchida, o catálogo real exige login individual.
5. Valide os acessos (especialmente técnicos inativos, clientes anônimos e separação por loja) e duas retiradas concorrentes antes da primeira contagem real. Ative backups adequados.

A sessão é autenticada via Supabase. O RPC valida permissões, saldo, identidade da conta, OS e idempotência no servidor. As movimentações e informações privadas não pertencem ao GitHub. O modo local é apenas para testes ou uso isolado; não é um estoque compartilhado. A migração SQL foi preparada, mas precisa de validação com um projeto real antes da operação.

## Testes

```bash
python3 build.py
node tests/core.test.js
node tests/basket.test.js
node tests/direct.test.js
node tests/ui-smoke.test.js
# Com Playwright e Chromium instalados:
node tests/browser.test.js
```

O teste de cesta é mantido somente para compatibilidade do núcleo legado; não há cesta na interface v0.3. Os testes do núcleo e DOM simulado foram executados. Validação de navegador real e integração Supabase ficam pendentes caso o ambiente não disponha desses serviços.
