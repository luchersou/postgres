# 06 — Row-Level Security (RLS)

`GRANT` decide quais **tabelas e colunas** uma role acessa. RLS decide quais **linhas**: cada vendedor vê e altera só os próprios pedidos; a gerente vê todos.

---

## Duas formas de saber quem está usando

| Forma | Como funciona | Quando usar |
|---|---|---|
| **Variável de sessão** | a aplicação conecta com um usuário só (`app_loja`) e informa quem está logado: `SET app.funcionario_id = '2'` | sistemas web: a aplicação controla a conexão |
| **Um usuário do banco por pessoa** | a política compara com `current_user` | quando as pessoas conectam direto no banco |

Na variável de sessão, quem conecta pode mudar o valor sozinho: só use quando a **aplicação** controla a conexão, nunca para pessoas conectando direto.

---

## Forma 1: a aplicação informa o funcionário

```sql
CREATE ROLE app_loja LOGIN;
GRANT USAGE ON SCHEMA loja TO app_loja;
GRANT SELECT, INSERT, UPDATE ON pedidos TO app_loja;

ALTER TABLE pedidos ENABLE ROW LEVEL SECURITY;
```

RLS ligado e nenhuma política criada: ninguém (além do dono e de superusuários) vê nada.

```sql
SET ROLE app_loja;
SELECT count(*) AS pedidos_visiveis FROM pedidos;
RESET ROLE;
```

Resultado:

```text
 pedidos_visiveis 
------------------
                0
(1 row)
```

### Política de leitura

`USING` é a condição que a linha precisa cumprir para ser **vista** (e alterada ou apagada).

```sql
CREATE POLICY pol_vendedor_le ON pedidos
    FOR SELECT
    TO app_loja
    USING (vendedor_id = nullif(current_setting('app.funcionario_id', true), '')::integer);
```

`current_setting('...', true)` devolve `NULL` em vez de erro se a variável não existir; `nullif` trata o texto vazio.

```sql
SET ROLE app_loja;

SET app.funcionario_id = '2';      -- Bruno
SELECT id, cliente_id, vendedor_id, status FROM pedidos ORDER BY id;
```

Resultado:

```text
 id | cliente_id | vendedor_id |  status   
----+------------+-------------+-----------
  1 |          1 |           2 | entregue
  3 |          2 |           2 | enviado
  5 |          4 |           2 | cancelado
(3 rows)
```

```sql
SET app.funcionario_id = '3';      -- Diego
SELECT id, cliente_id, vendedor_id, status FROM pedidos ORDER BY id;
```

Resultado:

```text
 id | cliente_id | vendedor_id |  status  
----+------------+-------------+----------
  2 |          1 |           3 | pago
  4 |          3 |           3 | pendente
(2 rows)
```

```sql
RESET app.funcionario_id;          -- ninguém informado: não vê nada
SELECT count(*) FROM pedidos;
RESET ROLE;
```

Resultado:

```text
 count 
-------
     0
(1 row)
```

### Várias políticas permissivas se somam (OR)

A gerente vê todos os pedidos:

```sql
CREATE POLICY pol_gerente_tudo ON pedidos
    FOR ALL
    TO app_loja
    USING (current_setting('app.papel', true) = 'gerente');

SET ROLE app_loja;
SET app.papel = 'gerente';
SELECT id, vendedor_id, status FROM pedidos ORDER BY id;
RESET app.papel;
RESET ROLE;
```

Resultado:

```text
 id | vendedor_id |  status   
----+-------------+-----------
  1 |           2 | entregue
  2 |           3 | pago
  3 |           2 | enviado
  4 |           3 | pendente
  5 |           2 | cancelado
(5 rows)
```

### Política de alteração: USING x WITH CHECK

- `USING`: quais linhas existentes podem ser alteradas;
- `WITH CHECK`: como a linha pode **ficar** depois da alteração (ou como pode ser inserida).

O vendedor altera os próprios pedidos, mas não pode passá-los para outro vendedor:

```sql
CREATE POLICY pol_vendedor_altera ON pedidos
    FOR UPDATE
    TO app_loja
    USING      (vendedor_id = nullif(current_setting('app.funcionario_id', true), '')::integer)
    WITH CHECK (vendedor_id = nullif(current_setting('app.funcionario_id', true), '')::integer);

CREATE POLICY pol_vendedor_insere ON pedidos
    FOR INSERT
    TO app_loja
    WITH CHECK (vendedor_id = nullif(current_setting('app.funcionario_id', true), '')::integer);
```

```sql
SET ROLE app_loja;
SET app.funcionario_id = '2';                  -- Bruno

BEGIN;
UPDATE pedidos SET status = 'entregue' WHERE id = 3 RETURNING id, status;   -- pedido dele
UPDATE pedidos SET status = 'entregue' WHERE id = 2 RETURNING id, status;   -- do Diego: invisível
ROLLBACK;
```

Resultado:

```text
 id |  status  
----+----------
  3 | entregue
(1 row)

 id | status 
----+--------
(0 rows)
```

O pedido do Diego não dá erro: para o Bruno, ele simplesmente não existe. Já passar um pedido próprio para outro vendedor viola o `WITH CHECK`:

```sql
UPDATE pedidos SET vendedor_id = 3 WHERE id = 3;
```

Resultado:

```text
ERROR:  new row violates row-level security policy for table "pedidos"
```

```sql
INSERT INTO pedidos (cliente_id, vendedor_id) VALUES (5, 3);   -- criando pedido em nome do Diego
```

Resultado:

```text
ERROR:  new row violates row-level security policy for table "pedidos"
```

```sql
RESET app.funcionario_id;
RESET ROLE;
```

---

## Forma 2: um usuário do banco por funcionário

O [entidades.md](../entidades.md) não liga funcionário a usuário do banco, então este exemplo cria uma tabela de ligação só para ele (removida no **Limpar**).

```sql
CREATE TABLE usuarios_funcionarios (
    usuario        name    PRIMARY KEY,
    funcionario_id integer NOT NULL REFERENCES funcionarios (id)
);
INSERT INTO usuarios_funcionarios VALUES ('bruno', 2), ('diego', 3);

CREATE ROLE bruno LOGIN;
CREATE ROLE diego LOGIN;
GRANT USAGE ON SCHEMA loja TO bruno, diego;
GRANT SELECT ON pedidos, usuarios_funcionarios TO bruno, diego;

CREATE POLICY pol_por_usuario ON pedidos
    FOR SELECT
    TO bruno, diego
    USING (vendedor_id = (SELECT funcionario_id
                          FROM usuarios_funcionarios
                          WHERE usuario = current_user));

SET ROLE diego;
SELECT id, vendedor_id, status FROM pedidos ORDER BY id;
RESET ROLE;
```

Resultado:

```text
 id | vendedor_id |  status  
----+-------------+----------
  2 |           3 | pago
  4 |           3 | pendente
(2 rows)
```

Aqui o Diego não tem como se passar pelo Bruno: `current_user` não pode ser alterado por ele.

---

## Política restritiva: um filtro que vale para todas

Permissivas (o padrão) se somam com `OR`; restritivas (`AS RESTRICTIVE`) se aplicam com `AND` por cima de todas. Pedido cancelado não aparece para ninguém, nem para a gerente:

```sql
CREATE POLICY pol_sem_cancelados ON pedidos
    AS RESTRICTIVE
    FOR SELECT
    USING (status <> 'cancelado');

SET ROLE app_loja;
SET app.papel = 'gerente';
SELECT id, vendedor_id, status FROM pedidos ORDER BY id;
RESET app.papel;
RESET ROLE;
```

Resultado:

```text
 id | vendedor_id |  status  
----+-------------+----------
  1 |           2 | entregue
  2 |           3 | pago
  3 |           2 | enviado
  4 |           3 | pendente
(4 rows)
```

---

## Quem ignora o RLS

- **Superusuários** e roles com **`BYPASSRLS`**: sempre.
- **O dono da tabela**: por padrão, sim. `FORCE ROW LEVEL SECURITY` aplica o RLS ao dono também.

Como superusuário (quem roda este arquivo), todos os pedidos aparecem:

```sql
SELECT count(*) AS superusuario_ve FROM pedidos;
```

Resultado:

```text
 superusuario_ve 
-----------------
               5
(1 row)
```

Um dono que não é superusuário:

```sql
CREATE ROLE dono_loja LOGIN;
GRANT USAGE ON SCHEMA loja TO dono_loja;
ALTER TABLE pedidos OWNER TO dono_loja;

SET ROLE dono_loja;
SELECT count(*) AS dono_ve FROM pedidos;
RESET ROLE;

ALTER TABLE pedidos FORCE ROW LEVEL SECURITY;

SET ROLE dono_loja;
SELECT count(*) AS dono_ve_com_force FROM pedidos;
RESET ROLE;
```

Resultado:

```text
 dono_ve 
---------
       5
(1 row)

 dono_ve_com_force 
-------------------
                 0
(1 row)
```

Com `FORCE`, o dono passa a seguir as políticas, e nenhuma política permissiva foi criada para ele: não vê nada.

`BYPASSRLS`: auditoria que precisa ver tudo, sem ser superusuária.

```sql
CREATE ROLE auditor LOGIN BYPASSRLS;
GRANT USAGE ON SCHEMA loja TO auditor;
GRANT SELECT ON pedidos TO auditor;

SET ROLE auditor;
SELECT count(*) AS auditor_ve FROM pedidos;
RESET ROLE;
```

Resultado:

```text
 auditor_ve 
------------
          5
(1 row)
```

---

## Listar as políticas

No psql: `\d pedidos` mostra as políticas no fim.

```sql
SELECT policyname, permissive, roles, cmd, qual AS using, with_check
FROM pg_policies
WHERE tablename = 'pedidos'
ORDER BY policyname;
```

Resultado:

```text
     policyname      | permissive  |     roles     |  cmd   |                                             using                                              |                                           with_check                                           
---------------------+-------------+---------------+--------+------------------------------------------------------------------------------------------------+------------------------------------------------------------------------------------------------
 pol_gerente_tudo    | PERMISSIVE  | {app_loja}    | ALL    | (current_setting('app.papel'::text, true) = 'gerente'::text)                                   | 
 pol_por_usuario     | PERMISSIVE  | {bruno,diego} | SELECT | (vendedor_id = ( SELECT usuarios_funcionarios.funcionario_id                                  +| 
                     |             |               |        |    FROM usuarios_funcionarios                                                                 +| 
                     |             |               |        |   WHERE (usuarios_funcionarios.usuario = CURRENT_USER)))                                       | 
 pol_sem_cancelados  | RESTRICTIVE | {public}      | SELECT | (status <> 'cancelado'::status_pedido)                                                         | 
 pol_vendedor_altera | PERMISSIVE  | {app_loja}    | UPDATE | (vendedor_id = (NULLIF(current_setting('app.funcionario_id'::text, true), ''::text))::integer) | (vendedor_id = (NULLIF(current_setting('app.funcionario_id'::text, true), ''::text))::integer)
 pol_vendedor_insere | PERMISSIVE  | {app_loja}    | INSERT |                                                                                                | (vendedor_id = (NULLIF(current_setting('app.funcionario_id'::text, true), ''::text))::integer)
 pol_vendedor_le     | PERMISSIVE  | {app_loja}    | SELECT | (vendedor_id = (NULLIF(current_setting('app.funcionario_id'::text, true), ''::text))::integer) | 
(6 rows)
```

```sql
SELECT relname, relrowsecurity AS rls_ligado, relforcerowsecurity AS force
FROM pg_class
WHERE relname = 'pedidos';
```

Resultado:

```text
 relname | rls_ligado | force 
---------+------------+-------
 pedidos | t          | t
(1 row)
```

---

## Limpar

```sql
DROP POLICY pol_vendedor_le     ON pedidos;
DROP POLICY pol_gerente_tudo    ON pedidos;
DROP POLICY pol_vendedor_altera ON pedidos;
DROP POLICY pol_vendedor_insere ON pedidos;
DROP POLICY pol_por_usuario     ON pedidos;
DROP POLICY pol_sem_cancelados  ON pedidos;

ALTER TABLE pedidos NO FORCE ROW LEVEL SECURITY;
ALTER TABLE pedidos DISABLE ROW LEVEL SECURITY;
ALTER TABLE pedidos OWNER TO postgres;

DROP TABLE usuarios_funcionarios;
DROP OWNED BY app_loja, bruno, diego, dono_loja, auditor;
DROP ROLE app_loja, bruno, diego, dono_loja, auditor;
```
