# 08 — Script completo

O modelo de acesso inteiro da loja num bloco só, com um teste de cada perfil.

**Pré-requisito:** DDL + carga do DML, conectado como superusuário (`postgres`).

| Role | Tipo | Pode |
|---|---|---|
| `leitura` | grupo | ler tudo, menos o salário |
| `equipe_vendas` | grupo | ler clientes e produtos; ler, criar e alterar pedidos e itens; registrar pagamentos. Cada vendedor só vê os próprios pedidos (RLS) |
| `estoque` | grupo | ler produtos e alterar só o estoque |
| `gerencia` | grupo | tudo de `leitura`, `equipe_vendas` e `estoque`, mais o salário e todos os pedidos |
| `carla` | usuária | gerência |
| `bruno`, `diego` | usuários | vendas |
| `elisa` | usuária | estoque |
| `analista` | usuário | leitura |

O RLS usa a tabela `usuarios_funcionarios`, que liga cada usuário do banco a um funcionário (veja a "Forma 2" do arquivo 06).

---

## O script

```sql
-- =====================================================================
-- Fechar o banco: só quem receber CONNECT entra
-- =====================================================================
REVOKE CONNECT ON DATABASE loja FROM PUBLIC;

-- =====================================================================
-- Grupos
-- =====================================================================
CREATE ROLE leitura       NOLOGIN;
CREATE ROLE equipe_vendas NOLOGIN;
CREATE ROLE estoque       NOLOGIN;
CREATE ROLE gerencia      NOLOGIN;

GRANT CONNECT ON DATABASE loja TO leitura, equipe_vendas, estoque, gerencia;
GRANT USAGE ON SCHEMA loja    TO leitura, equipe_vendas, estoque, gerencia;

-- leitura: tudo, menos o salário
GRANT SELECT ON categorias, produtos, clientes, pedidos, itens_pedido, pagamentos TO leitura;
GRANT SELECT (id, nome, cargo, gerente_id, admitido_em) ON funcionarios TO leitura;
GRANT SELECT ON v_pedidos_resumo, v_produtos_disponiveis, v_categorias_caminho,
                mv_vendas_mensais TO leitura;

-- vendas
GRANT SELECT ON clientes, produtos, categorias TO equipe_vendas;
GRANT SELECT, INSERT, UPDATE ON pedidos, itens_pedido TO equipe_vendas;
GRANT DELETE ON itens_pedido TO equipe_vendas;
GRANT SELECT, INSERT ON pagamentos TO equipe_vendas;

-- estoque
GRANT SELECT (id, nome, categoria_id, estoque, ativo) ON produtos TO estoque;
GRANT UPDATE (estoque) ON produtos TO estoque;

-- gerência: herda os três grupos e vê o salário
GRANT leitura, equipe_vendas, estoque TO gerencia;
GRANT SELECT ON funcionarios TO gerencia;

-- =====================================================================
-- Usuários
-- =====================================================================
CREATE ROLE carla    LOGIN PASSWORD 'troque-esta-senha';
CREATE ROLE bruno    LOGIN PASSWORD 'troque-esta-senha';
CREATE ROLE diego    LOGIN PASSWORD 'troque-esta-senha';
CREATE ROLE elisa    LOGIN PASSWORD 'troque-esta-senha';
CREATE ROLE analista LOGIN PASSWORD 'troque-esta-senha';

GRANT gerencia      TO carla;
GRANT equipe_vendas TO bruno, diego;
GRANT estoque       TO elisa;
GRANT leitura       TO analista;

-- =====================================================================
-- Row-Level Security: cada vendedor vê só os próprios pedidos
-- =====================================================================
CREATE TABLE usuarios_funcionarios (
    usuario        name    PRIMARY KEY,
    funcionario_id integer NOT NULL REFERENCES funcionarios (id)
);
INSERT INTO usuarios_funcionarios VALUES
    ('carla', 1), ('bruno', 2), ('diego', 3), ('elisa', 4);
GRANT SELECT ON usuarios_funcionarios TO equipe_vendas;

ALTER TABLE pedidos ENABLE ROW LEVEL SECURITY;

-- vendedor: lê, cria e altera só os próprios pedidos
CREATE POLICY pol_vendedor ON pedidos
    FOR ALL
    TO equipe_vendas
    USING      (vendedor_id = (SELECT funcionario_id FROM usuarios_funcionarios
                               WHERE usuario = current_user))
    WITH CHECK (vendedor_id = (SELECT funcionario_id FROM usuarios_funcionarios
                               WHERE usuario = current_user));

-- gerência e leitura (relatórios): veem todos
CREATE POLICY pol_gerencia ON pedidos FOR ALL    TO gerencia USING (true) WITH CHECK (true);
CREATE POLICY pol_leitura  ON pedidos FOR SELECT TO leitura  USING (true);
```

---

## Testar cada perfil

### Analista: lê tudo, menos o salário

```sql
SET ROLE analista;
SELECT count(*) AS pedidos, (SELECT count(*) FROM clientes) AS clientes FROM pedidos;
```

Resultado:

```text
 pedidos | clientes 
---------+----------
       5 |        5
(1 row)
```

```sql
SELECT nome, salario FROM funcionarios;
```

Resultado:

```text
ERROR:  permission denied for table funcionarios
```

### Bruno: só os pedidos dele

```sql
SET ROLE bruno;
SELECT id, vendedor_id, status FROM pedidos ORDER BY id;
```

Resultado:

```text
 id | vendedor_id |  status   
----+-------------+-----------
  1 |           2 | entregue
  3 |           2 | enviado
  5 |           2 | cancelado
(3 rows)
```

```sql
SELECT count(*) FROM funcionarios;    -- vendas não lê funcionários
```

Resultado:

```text
ERROR:  permission denied for table funcionarios
```

```sql
INSERT INTO pedidos (cliente_id, vendedor_id) VALUES (5, 3);   -- em nome do Diego
```

Resultado:

```text
ERROR:  new row violates row-level security policy for table "pedidos"
```

### Elisa: só o estoque

```sql
SET ROLE elisa;

BEGIN;
UPDATE produtos SET estoque = estoque + 10 WHERE id = 3 RETURNING id, nome, estoque;
ROLLBACK;
```

Resultado:

```text
 id |  nome   | estoque 
----+---------+---------
  3 | Teclado |      10
(1 row)
```

```sql
UPDATE produtos SET preco = 1 WHERE id = 3;
```

Resultado:

```text
ERROR:  permission denied for table produtos
```

### Carla: tudo, inclusive salário e todos os pedidos

```sql
SET ROLE carla;
SELECT (SELECT count(*) FROM pedidos)          AS pedidos,
       (SELECT sum(salario) FROM funcionarios) AS folha_salarial;
RESET ROLE;
```

Resultado:

```text
 pedidos | folha_salarial 
---------+----------------
       5 |       18500.00
(1 row)
```

---

## Resumo do que cada um pode

```sql
SELECT u.usuario,
       has_table_privilege(u.usuario, 'loja.pedidos', 'SELECT')                     AS le_pedidos,
       has_table_privilege(u.usuario, 'loja.pedidos', 'INSERT')                     AS cria_pedidos,
       has_column_privilege(u.usuario, 'loja.funcionarios', 'salario', 'SELECT')    AS ve_salario,
       has_column_privilege(u.usuario, 'loja.produtos', 'estoque', 'UPDATE')        AS altera_estoque,
       has_column_privilege(u.usuario, 'loja.produtos', 'preco', 'UPDATE')          AS altera_preco
FROM (VALUES ('carla'), ('bruno'), ('diego'), ('elisa'), ('analista')) AS u (usuario)
ORDER BY u.usuario;
```

Resultado:

```text
 usuario  | le_pedidos | cria_pedidos | ve_salario | altera_estoque | altera_preco 
----------+------------+--------------+------------+----------------+--------------
 analista | t          | f            | f          | f              | f
 bruno    | t          | t            | f          | f              | f
 carla    | t          | t            | t          | t              | f
 diego    | t          | t            | f          | f              | f
 elisa    | f          | f            | f          | t              | f
(5 rows)
```

---

## Remover o modelo inteiro

Desfaz tudo o que o script criou e devolve o `CONNECT` ao `PUBLIC`.

```sql
DROP POLICY pol_vendedor ON pedidos;
DROP POLICY pol_gerencia ON pedidos;
DROP POLICY pol_leitura  ON pedidos;
ALTER TABLE pedidos DISABLE ROW LEVEL SECURITY;
DROP TABLE usuarios_funcionarios;

GRANT CONNECT ON DATABASE loja TO PUBLIC;

DROP OWNED BY leitura, equipe_vendas, estoque, gerencia;
DROP ROLE carla, bruno, diego, elisa, analista;
DROP ROLE leitura, equipe_vendas, estoque, gerencia;
```
