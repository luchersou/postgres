# 07 — Views

View é uma consulta salva com nome: você consulta como se fosse uma tabela.
Materialized view guarda o resultado e só atualiza quando você manda.

> Sem dados, as views retornam vazio. Os resultados abaixo são com o [dados.json](../dados.json) carregado (isso é feito na pasta DML).

---

## VIEW: resumo de cada pedido

O total do pedido não fica gravado em nenhuma tabela: a view calcula.

```sql
CREATE VIEW v_pedidos_resumo AS
SELECT p.id                                              AS pedido_id,
       c.nome                                            AS cliente,
       f.nome                                            AS vendedor,
       p.status,
       p.data,
       count(i.produto_id)                               AS itens,
       coalesce(sum(i.quantidade * i.preco_unitario), 0) AS total
FROM pedidos p
JOIN clientes c          ON c.id = p.cliente_id
LEFT JOIN funcionarios f ON f.id = p.vendedor_id
LEFT JOIN itens_pedido i ON i.pedido_id = p.id
GROUP BY p.id, c.nome, f.nome;

SELECT * FROM v_pedidos_resumo ORDER BY pedido_id;
```

Resultado:

```text
 pedido_id |    cliente    |  vendedor   |  status   |    data    | itens |  total  
-----------+---------------+-------------+-----------+------------+-------+---------
         1 | Ana Souza     | Bruno Costa | entregue  | 2026-10-05 |     2 | 4620.00
         2 | Ana Souza     | Diego Ramos | pago      | 2026-11-12 |     1 | 2400.00
         3 | Caio Lima     | Bruno Costa | enviado   | 2026-11-20 |     2 |  300.00
         4 | Júlia Martins | Diego Ramos | pendente  | 2026-12-10 |     1 | 4500.00
         5 | Marcos Alves  | Bruno Costa | cancelado | 2026-09-15 |     1 |  250.00
(5 rows)
```

---

## CREATE OR REPLACE: mudar a consulta

Só pode **acrescentar** colunas no fim; mudar ou tirar colunas exige `DROP VIEW` e criar de novo.

```sql
CREATE VIEW v_produtos_disponiveis AS
SELECT id, nome, preco, estoque
FROM produtos
WHERE ativo AND estoque > 0;

CREATE OR REPLACE VIEW v_produtos_disponiveis AS
SELECT id, nome, preco, estoque, tags
FROM produtos
WHERE ativo AND estoque > 0;

SELECT * FROM v_produtos_disponiveis ORDER BY id;
```

Resultado:

```text
 id |      nome      |  preco  | estoque |        tags         
----+----------------+---------+---------+---------------------
  1 | Notebook       | 4500.00 |       5 | {trabalho,portatil}
  2 | Mouse          |  120.00 |      30 | {sem-fio}
  4 | Monitor        | 1200.00 |       8 | {trabalho}
  5 | SQL na Prática |   90.00 |      15 | {banco-de-dados}
(4 rows)
```

---

## View atualizável + WITH CHECK OPTION

View simples (uma tabela, sem agregação) aceita INSERT/UPDATE/DELETE. `WITH CHECK OPTION` impede gravar uma linha que a própria view não mostraria.

```sql
CREATE VIEW v_clientes_pr AS
SELECT id, nome, email, cpf, cidade, estado
FROM clientes
WHERE estado = 'PR'
WITH CHECK OPTION;

INSERT INTO v_clientes_pr (nome, email, cpf, cidade, estado)
VALUES ('Rita Melo', 'rita@email.com', '66677788899', 'Recife', 'PE');   -- falha: não é PR
```

Resultado:

```text
ERROR:  new row violates check option for view "v_clientes_pr"
DETAIL:  Failing row contains (6, Rita Melo, rita@email.com, 66677788899, null, Recife, PE, t).
```

---

## RECURSIVE VIEW: o caminho de cada categoria

Percorre o auto-relacionamento `categoria_pai_id` até a raiz.

```sql
CREATE RECURSIVE VIEW v_categorias_caminho (id, nome, caminho) AS
    SELECT id, nome, nome::text
    FROM categorias
    WHERE categoria_pai_id IS NULL
  UNION ALL
    SELECT c.id, c.nome, v.caminho || ' > ' || c.nome
    FROM categorias c
    JOIN v_categorias_caminho v ON c.categoria_pai_id = v.id;

SELECT * FROM v_categorias_caminho ORDER BY caminho;
```

Resultado:

```text
 id |    nome     |                 caminho                 
----+-------------+-----------------------------------------
  1 | Eletrônicos | Eletrônicos
  2 | Informática | Eletrônicos > Informática
  3 | Periféricos | Eletrônicos > Informática > Periféricos
  4 | Livros      | Livros
(4 rows)
```

---

## MATERIALIZED VIEW: vendas por mês

Guarda o resultado em disco: leitura rápida, mas fica desatualizada até o `REFRESH`.

```sql
CREATE MATERIALIZED VIEW mv_vendas_mensais AS
SELECT date_trunc('month', p.data)::date        AS mes,
       count(DISTINCT p.id)                     AS pedidos,
       sum(i.quantidade * i.preco_unitario)     AS faturamento
FROM pedidos p
JOIN itens_pedido i ON i.pedido_id = p.id
WHERE p.status IN ('pago', 'enviado', 'entregue')
GROUP BY 1;

-- índice único: necessário para o REFRESH ... CONCURRENTLY
CREATE UNIQUE INDEX ux_mv_vendas_mensais_mes ON mv_vendas_mensais (mes);

SELECT * FROM mv_vendas_mensais ORDER BY mes;
```

Resultado:

```text
    mes     | pedidos | faturamento 
------------+---------+-------------
 2026-10-01 |       1 |     4620.00
 2026-11-01 |       2 |     2700.00
(2 rows)
```

```sql
REFRESH MATERIALIZED VIEW mv_vendas_mensais;               -- recalcula (bloqueia leituras)
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_vendas_mensais;  -- recalcula sem bloquear leituras
```

---

## Renomear, listar e apagar

```sql
ALTER VIEW v_clientes_pr RENAME TO v_clientes_parana;

SELECT table_name AS view FROM information_schema.views WHERE table_schema = 'loja';
SELECT matviewname FROM pg_matviews WHERE schemaname = 'loja';

SELECT pg_get_viewdef('v_produtos_disponiveis', true);   -- o SQL guardado

DROP VIEW v_clientes_parana;
DROP VIEW IF EXISTS v_clientes_parana;   -- só avisa
```

Resultado:

```text
          view          
------------------------
 v_pedidos_resumo
 v_produtos_disponiveis
 v_categorias_caminho
 v_clientes_parana
(4 rows)

    matviewname    
-------------------
 mv_vendas_mensais
(1 row)

         pg_get_viewdef         
--------------------------------
  SELECT id,                   +
     nome,                     +
     preco,                    +
     estoque,                  +
     tags                      +
    FROM produtos              +
   WHERE ativo AND estoque > 0;
(1 row)

NOTICE:  view "v_clientes_parana" does not exist, skipping
```
