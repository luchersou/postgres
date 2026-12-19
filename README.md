# Manual prático de PostgreSQL

Comandos prontos para executar, organizados pelas cinco categorias da linguagem SQL. Todos os exemplos usam a mesma loja virtual:

- [entidades.md](entidades.md): as tabelas e os relacionamentos (categorias, produtos, clientes, funcionários, pedidos, itens e pagamentos);
- [dados.json](dados.json): os registros de exemplo.

Cada arquivo traz os comandos e, logo abaixo, o **resultado real** da execução no PostgreSQL 19.

---

## Como começar

1. Crie o banco e as tabelas: [DDL / 09 — Script completo](<DDL (Definição de Dados)/09-script-completo.md>).
2. Carregue os dados: [DML / 01 — Carga dos dados](<DML (Manipulação de Dados)/01-carga-dos-dados.md>).
3. Siga qualquer pasta, na ordem dos arquivos.

Os arquivos de DML, DCL e TCL desfazem o que alteram (com `ROLLBACK` ou um bloco "Limpar" no final), então os dados continuam iguais aos do `dados.json` para o próximo arquivo.

---

## As pastas

| Pasta | Categoria | Comandos principais |
|---|---|---|
| [DDL (Definição de Dados)](<DDL (Definição de Dados)/>) | estrutura do banco | `CREATE`, `ALTER`, `DROP` |
| [DML (Manipulação de Dados)](<DML (Manipulação de Dados)/>) | alterar os dados | `INSERT`, `UPDATE`, `DELETE`, `MERGE` |
| [DQL (Consulta de Dados)](<DQL (Consulta de Dados)/>) | consultar os dados | `SELECT` |
| [DCL (Controle de Dados)](<DCL (Controle de Dados)/>) | acesso e segurança | `GRANT`, `REVOKE`, RLS |
| [TCL (Controle de Transações)](<TCL (Controle de Transações)/>) | transações e concorrência | `BEGIN`, `COMMIT`, `ROLLBACK`, locks |

### DDL — Definição de Dados

| # | Arquivo |
|---|---|
| 01 | [Banco e schema](<DDL (Definição de Dados)/01-banco-e-schema.md>) |
| 02 | [Tipos de dados](<DDL (Definição de Dados)/02-tipos-de-dados.md>) |
| 03 | [CREATE TABLE](<DDL (Definição de Dados)/03-create-table.md>) |
| 04 | [Constraints](<DDL (Definição de Dados)/04-constraints.md>) |
| 05 | [ALTER TABLE](<DDL (Definição de Dados)/05-alter-table.md>) |
| 06 | [Índices](<DDL (Definição de Dados)/06-indices.md>) |
| 07 | [Views](<DDL (Definição de Dados)/07-views.md>) |
| 08 | [DROP e TRUNCATE](<DDL (Definição de Dados)/08-drop-e-truncate.md>) |
| 09 | [Script completo](<DDL (Definição de Dados)/09-script-completo.md>) |

### DML — Manipulação de Dados

| # | Arquivo |
|---|---|
| 01 | [Carga dos dados](<DML (Manipulação de Dados)/01-carga-dos-dados.md>) |
| 02 | [INSERT](<DML (Manipulação de Dados)/02-insert.md>) |
| 03 | [UPDATE](<DML (Manipulação de Dados)/03-update.md>) |
| 04 | [DELETE](<DML (Manipulação de Dados)/04-delete.md>) |
| 05 | [Upsert: INSERT ... ON CONFLICT](<DML (Manipulação de Dados)/05-upsert-on-conflict.md>) |
| 06 | [MERGE](<DML (Manipulação de Dados)/06-merge.md>) |
| 07 | [CTEs que modificam dados](<DML (Manipulação de Dados)/07-cte-que-modificam-dados.md>) |
| 08 | [TRUNCATE](<DML (Manipulação de Dados)/08-truncate.md>) |
| 09 | [COPY: importar e exportar CSV](<DML (Manipulação de Dados)/09-copy.md>) |

### DQL — Consulta de Dados

| # | Arquivo |
|---|---|
| 01 | [SELECT básico](<DQL (Consulta de Dados)/01-select-basico.md>) |
| 02 | [WHERE](<DQL (Consulta de Dados)/02-where.md>) |
| 03 | [ORDER BY e paginação](<DQL (Consulta de Dados)/03-order-by-e-paginacao.md>) |
| 04 | [Funções e expressões](<DQL (Consulta de Dados)/04-funcoes-e-expressoes.md>) |
| 05 | [Agregação: GROUP BY e HAVING](<DQL (Consulta de Dados)/05-agregacao.md>) |
| 06 | [JOINs](<DQL (Consulta de Dados)/06-joins.md>) |
| 07 | [Subqueries](<DQL (Consulta de Dados)/07-subqueries.md>) |
| 08 | [CTE (WITH) e recursão](<DQL (Consulta de Dados)/08-cte-e-recursao.md>) |
| 09 | [Window functions](<DQL (Consulta de Dados)/09-window-functions.md>) |
| 10 | [Operações de conjunto: UNION, INTERSECT, EXCEPT](<DQL (Consulta de Dados)/10-operacoes-de-conjunto.md>) |
| 11 | [Relatórios da loja](<DQL (Consulta de Dados)/11-relatorios-da-loja.md>) |

### DCL — Controle de Dados

Roles valem para o servidor inteiro: rode como superusuário (`postgres`). Cada arquivo termina com um bloco "Limpar".

| # | Arquivo |
|---|---|
| 01 | [Roles e usuários](<DCL (Controle de Dados)/01-roles-e-usuarios.md>) |
| 02 | [GRANT e REVOKE](<DCL (Controle de Dados)/02-grant-e-revoke.md>) |
| 03 | [Grupos e herança](<DCL (Controle de Dados)/03-grupos-e-heranca.md>) |
| 04 | [Permissão por coluna e views seguras](<DCL (Controle de Dados)/04-colunas-e-views-seguras.md>) |
| 05 | [Dono dos objetos e permissões padrão](<DCL (Controle de Dados)/05-ownership-e-default-privileges.md>) |
| 06 | [Row-Level Security (RLS)](<DCL (Controle de Dados)/06-row-level-security.md>) |
| 07 | [Consultar permissões](<DCL (Controle de Dados)/07-consultar-permissoes.md>) |
| 08 | [Script completo](<DCL (Controle de Dados)/08-script-completo.md>) |

### TCL — Controle de Transações

Os arquivos 04, 05, 06, 08 e 09 simulam usuários ao mesmo tempo: abra dois ou três terminais do psql e rode cada bloco na sessão indicada (`-- Sessão A`, `B` ou `C`).

| # | Arquivo |
|---|---|
| 01 | [BEGIN, COMMIT e ROLLBACK](<TCL (Controle de Transações)/01-begin-commit-rollback.md>) |
| 02 | [Uma transação de negócio: fechar um pedido](<TCL (Controle de Transações)/02-transacao-de-negocio.md>) |
| 03 | [Savepoints](<TCL (Controle de Transações)/03-savepoints.md>) |
| 04 | [Níveis de isolamento](<TCL (Controle de Transações)/04-niveis-de-isolamento.md>) |
| 05 | [Locks de linha: SELECT ... FOR UPDATE](<TCL (Controle de Transações)/05-locks-de-linha.md>) |
| 06 | [Locks de tabela e deadlock](<TCL (Controle de Transações)/06-locks-de-tabela-e-deadlock.md>) |
| 07 | [Opções da transação](<TCL (Controle de Transações)/07-opcoes-da-transacao.md>) |
| 08 | [Monitorar transações e locks](<TCL (Controle de Transações)/08-monitorar-transacoes.md>) |
| 09 | [Advisory locks e transações em procedures](<TCL (Controle de Transações)/09-advisory-locks-e-procedures.md>) |
