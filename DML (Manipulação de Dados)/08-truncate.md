# 08 — TRUNCATE

Esvazia tabelas inteiras de uma vez, sem olhar linha por linha.

| | `DELETE` | `TRUNCATE` |
|---|---|---|
| `WHERE` | sim | não: sempre a tabela toda |
| `RETURNING` | sim | não |
| Velocidade em tabela grande | lenta (linha a linha) | instantânea |
| Espaço em disco | liberado depois, pelo VACUUM | liberado na hora |
| Contador do IDENTITY | continua | continua, ou zera com `RESTART IDENTITY` |
| Ações das FKs (`SET NULL`, `CASCADE`) | respeita, linha a linha | ignora: exige `CASCADE` e esvazia as tabelas que apontam para ela |
| Triggers de DELETE | disparam | não disparam |
| Trava a tabela | só as linhas apagadas | a tabela inteira |
| Pode ser desfeito com `ROLLBACK` | sim | sim |

Tudo roda dentro de `BEGIN ... ROLLBACK`: no fim, os dados voltam a ser os do `dados.json`. Rode os blocos em ordem, na mesma sessão.

```sql
BEGIN;
```

---

## Uma tabela e várias de uma vez

```sql
TRUNCATE pagamentos;

TRUNCATE itens_pedido, pagamentos;   -- várias no mesmo comando

SELECT (SELECT count(*) FROM itens_pedido) AS itens,
       (SELECT count(*) FROM pagamentos)   AS pagamentos;
```

Resultado:

```text
 itens | pagamentos 
-------+------------
     0 |          0
(1 row)
```

---

## DELETE x TRUNCATE na prática: funcionários

Com `DELETE`, a FK `ON DELETE SET NULL` de `pedidos.vendedor_id` funciona: os pedidos ficam, sem vendedor. E o próximo `id` continua de onde parou.

```sql
DELETE FROM funcionarios;

SELECT id, vendedor_id FROM pedidos ORDER BY id;

INSERT INTO funcionarios (nome, cargo, salario)
VALUES ('Gil Torres', 'Gerente', 9500.00)
RETURNING id, nome;
```

Resultado:

```text
 id | vendedor_id 
----+-------------
  1 |            
  2 |            
  3 |            
  4 |            
  5 |            
(5 rows)

 id |    nome    
----+------------
  5 | Gil Torres
(1 row)
```

Com `TRUNCATE ... CASCADE`, a regra `SET NULL` é ignorada: **os pedidos inteiros somem**, e com eles itens e pagamentos. `RESTART IDENTITY` volta o contador para 1.

```sql
TRUNCATE funcionarios RESTART IDENTITY CASCADE;

SELECT count(*) AS pedidos FROM pedidos;

INSERT INTO funcionarios (nome, cargo, salario)
VALUES ('Gil Torres', 'Gerente', 9500.00)
RETURNING id, nome;
```

Resultado:

```text
NOTICE:  truncate cascades to table "pedidos"
NOTICE:  truncate cascades to table "itens_pedido"
NOTICE:  truncate cascades to table "pagamentos"
 pedidos 
---------
       0
(1 row)

 id |    nome    
----+------------
  1 | Gil Torres
(1 row)
```

---

## Desfazer

```sql
ROLLBACK;

SELECT (SELECT count(*) FROM funcionarios) AS funcionarios,
       (SELECT count(*) FROM pedidos)      AS pedidos,
       (SELECT count(*) FROM itens_pedido) AS itens,
       (SELECT count(*) FROM pagamentos)   AS pagamentos;
```

Resultado:

```text
 funcionarios | pedidos | itens | pagamentos 
--------------+---------+-------+------------
            4 |       5 |     7 |          3
(1 row)
```

---

## TRUNCATE em tabela referenciada, sem CASCADE

Fora da transação; falha e não apaga nada.

```sql
TRUNCATE clientes;
```

Resultado:

```text
ERROR:  cannot truncate a table referenced in a foreign key constraint
DETAIL:  Table "pedidos" references "clientes".
HINT:  Truncate table "pedidos" at the same time, or use TRUNCATE ... CASCADE.
```

O erro é uma proteção: `TRUNCATE clientes CASCADE` esvaziaria também `pedidos`, `itens_pedido` e `pagamentos`.
