# 02 — GRANT e REVOKE

`GRANT` dá uma permissão a uma role; `REVOKE` tira. Sem permissão, a role não enxerga nem altera nada.

| Objeto | Permissões |
|---|---|
| `DATABASE` | `CONNECT`, `CREATE` (schemas), `TEMPORARY` |
| `SCHEMA` | `USAGE` (acessar objetos dentro), `CREATE` (criar objetos) |
| `TABLE` / `VIEW` | `SELECT`, `INSERT`, `UPDATE`, `DELETE`, `TRUNCATE`, `REFERENCES`, `TRIGGER`, `MAINTAIN` |
| `SEQUENCE` | `USAGE`, `SELECT`, `UPDATE` |
| `FUNCTION` / `PROCEDURE` | `EXECUTE` |
| `TYPE` / `DOMAIN` | `USAGE` |

Para ler uma tabela, a role precisa de **duas** permissões: `USAGE` no schema **e** `SELECT` na tabela.

```sql
CREATE ROLE analista LOGIN;
CREATE ROLE app_loja LOGIN;
```

---

## Passo a passo: liberando leitura para o analista

Sem nenhuma permissão:

```sql
SET ROLE analista;
SELECT count(*) FROM loja.produtos;
```

Resultado:

```text
ERROR:  permission denied for schema loja
LINE 1: SELECT count(*) FROM loja.produtos;
                             ^
```

Com `USAGE` no schema, o erro muda: agora falta a permissão na tabela.

```sql
RESET ROLE;
GRANT USAGE ON SCHEMA loja TO analista;

SET ROLE analista;
SELECT count(*) FROM produtos;
```

Resultado:

```text
ERROR:  permission denied for table produtos
```

Com `SELECT` na tabela:

```sql
RESET ROLE;
GRANT SELECT ON produtos TO analista;

SET ROLE analista;
SELECT nome, preco FROM produtos ORDER BY preco DESC LIMIT 3;
```

Resultado:

```text
      nome      |  preco  
----------------+---------
 Notebook       | 4500.00
 Monitor        | 1200.00
 Fone de Ouvido |  300.00
(3 rows)
```

Ler não é escrever:

```sql
UPDATE produtos SET preco = 1 WHERE id = 1;
```

Resultado:

```text
ERROR:  permission denied for table produtos
```

---

## Várias tabelas de uma vez

```sql
RESET ROLE;

GRANT SELECT ON clientes, pedidos, itens_pedido TO analista;   -- uma lista
GRANT SELECT ON ALL TABLES IN SCHEMA loja TO analista;         -- todas as que existem hoje

SET ROLE analista;
SELECT count(*) AS pedidos FROM pedidos;
RESET ROLE;
```

Resultado:

```text
 pedidos 
---------
       5
(1 row)
```

`ALL TABLES IN SCHEMA` vale só para as tabelas que **já existem**. Para as que forem criadas depois, use `ALTER DEFAULT PRIVILEGES` (arquivo 05).

---

## Perfil da aplicação: lê e grava, mas não apaga

```sql
GRANT CONNECT ON DATABASE loja TO app_loja;
GRANT USAGE ON SCHEMA loja TO app_loja;
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA loja TO app_loja;
GRANT DELETE ON itens_pedido TO app_loja;      -- só aqui pode apagar (tirar item do carrinho)
```

Inserir funciona. Em colunas `IDENTITY`, a role **não** precisa de permissão na sequence (com `serial`, precisaria de `USAGE` nela).

```sql
SET ROLE app_loja;

BEGIN;
INSERT INTO clientes (nome, email, cpf, cidade, estado)
VALUES ('Rita Melo', 'rita@email.com', '66677788899', 'Recife', 'PE')
RETURNING id, nome;
ROLLBACK;
```

Resultado:

```text
 id |   nome    
----+-----------
  6 | Rita Melo
(1 row)
```

Apagar cliente, não:

```sql
DELETE FROM clientes WHERE id = 5;
```

Resultado:

```text
ERROR:  permission denied for table clientes
```

```sql
TRUNCATE pagamentos;
```

Resultado:

```text
ERROR:  permission denied for table pagamentos
```

```sql
RESET ROLE;
```

---

## WITH GRANT OPTION: repassar a permissão

A gerente recebe `SELECT` em produtos e pode repassá-lo.

```sql
CREATE ROLE carla LOGIN;
CREATE ROLE bruno LOGIN;
GRANT USAGE ON SCHEMA loja TO carla, bruno;

GRANT SELECT ON produtos TO carla WITH GRANT OPTION;

SET ROLE carla;
GRANT SELECT ON produtos TO bruno;      -- a Carla repassa para o Bruno
RESET ROLE;

SET ROLE bruno;
SELECT count(*) AS produtos_que_bruno_ve FROM produtos;
RESET ROLE;
```

Resultado:

```text
 produtos_que_bruno_ve 
-----------------------
                     6
(1 row)
```

Tirar a permissão da Carla falha, porque o Bruno depende dela:

```sql
REVOKE SELECT ON produtos FROM carla;
```

Resultado:

```text
ERROR:  dependent privileges exist
HINT:  Use CASCADE to revoke them too.
```

`CASCADE` tira da Carla e de quem recebeu dela:

```sql
REVOKE SELECT ON produtos FROM carla CASCADE;

SET ROLE bruno;
SELECT count(*) FROM produtos;
```

Resultado:

```text
ERROR:  permission denied for table produtos
```

```sql
RESET ROLE;
```

---

## REVOKE

```sql
REVOKE INSERT ON clientes FROM app_loja;                       -- uma permissão
REVOKE UPDATE, DELETE ON itens_pedido FROM app_loja;           -- várias
REVOKE ALL ON ALL TABLES IN SCHEMA loja FROM analista;         -- tudo, em todas
REVOKE GRANT OPTION FOR SELECT ON produtos FROM carla;         -- só o direito de repassar
```

---

## PUBLIC: todas as roles

`PUBLIC` é um grupo implícito de que **todas** as roles fazem parte, inclusive as que forem criadas no futuro.

```sql
GRANT SELECT ON categorias TO PUBLIC;       -- qualquer role lê categorias
REVOKE SELECT ON categorias FROM PUBLIC;
```

Por padrão, `PUBLIC` pode conectar em qualquer banco. Para fechar o banco e liberar só para quem precisa:

```sql
REVOKE CONNECT ON DATABASE loja FROM PUBLIC;
GRANT CONNECT ON DATABASE loja TO app_loja, analista;

SELECT datname, datacl FROM pg_database WHERE datname = 'loja';
```

Resultado:

```text
 datname |                                   datacl                                    
---------+-----------------------------------------------------------------------------
 loja    | {=T/postgres,postgres=CTc/postgres,app_loja=c/postgres,analista=c/postgres}
(1 row)
```

---

## Ver as permissões de uma tabela

No psql: `\dp produtos`. Cada item é `role=letras/quem_concedeu`; `*` depois da letra = com `GRANT OPTION`.

| Letra | Permissão | Letra | Permissão |
|---|---|---|---|
| `r` | SELECT | `D` | TRUNCATE |
| `a` | INSERT | `x` | REFERENCES |
| `w` | UPDATE | `t` | TRIGGER |
| `d` | DELETE | `m` | MAINTAIN |

```sql
SELECT relname AS tabela, relacl AS permissoes
FROM pg_class
WHERE relname IN ('produtos', 'clientes', 'itens_pedido')
ORDER BY relname;
```

Resultado:

```text
    tabela    |                     permissoes                     
--------------+----------------------------------------------------
 clientes     | {postgres=arwdDxtm/postgres,app_loja=rw/postgres}
 itens_pedido | {postgres=arwdDxtm/postgres,app_loja=ar/postgres}
 produtos     | {postgres=arwdDxtm/postgres,app_loja=arw/postgres}
(3 rows)
```

O arquivo 07 mostra formas mais legíveis de consultar permissões.

---

## Limpar

`DROP OWNED BY` remove todas as permissões dadas às roles (arquivo 05); depois o `DROP ROLE` funciona. O `CONNECT` do `PUBLIC` volta ao padrão.

```sql
GRANT CONNECT ON DATABASE loja TO PUBLIC;
DROP OWNED BY analista, app_loja, carla, bruno;
DROP ROLE analista, app_loja, carla, bruno;
```
