# 06 — MERGE

Compara uma tabela com uma lista de origem e, num comando só, decide linha a linha: `UPDATE`, `INSERT`, `DELETE` ou nada.

| Cláusula | Quando |
|---|---|
| `WHEN MATCHED` | a linha existe nas duas |
| `WHEN NOT MATCHED` | existe só na origem (normalmente: `INSERT`) |
| `WHEN NOT MATCHED BY SOURCE` | existe só na tabela de destino (PG17+) |

Cada cláusula pode ter um `AND condição` extra; vale a primeira que bater, de cima para baixo.

Tudo roda dentro de `BEGIN ... ROLLBACK`: no fim, os dados voltam a ser os do `dados.json`. Rode os blocos em ordem, na mesma sessão.

```sql
BEGIN;
```

---

## Recebimento de mercadorias

Chegou uma remessa: produtos que já existem ganham estoque, um produto inativo volta à venda com preço novo, e um produto novo é cadastrado.

```sql
CREATE TEMP TABLE recebimento (
    produto_id   integer,          -- NULL = produto novo
    nome         varchar(120),
    categoria_id integer,
    preco        numeric(10,2),
    quantidade   integer
);

INSERT INTO recebimento VALUES
    (3,    'Teclado',        3, 250.00, 20),   -- existe, estoque 0
    (6,    'Fone de Ouvido', 1, 280.00,  5),   -- existe, mas inativo
    (NULL, 'Headset Gamer',  3, 450.00,  7);   -- não existe
```

```sql
MERGE INTO produtos p
USING recebimento r ON r.produto_id = p.id
WHEN MATCHED AND NOT p.ativo THEN
    UPDATE SET estoque = p.estoque + r.quantidade,
               preco   = r.preco,
               ativo   = true
WHEN MATCHED THEN
    UPDATE SET estoque = p.estoque + r.quantidade
WHEN NOT MATCHED THEN
    INSERT (nome, categoria_id, preco, estoque)
    VALUES (r.nome, r.categoria_id, r.preco, r.quantidade)
RETURNING merge_action() AS acao, p.id, p.nome, p.preco, p.estoque, p.ativo;
```

Resultado:

```text
  acao  | id |      nome      | preco  | estoque | ativo 
--------+----+----------------+--------+---------+-------
 UPDATE |  3 | Teclado        | 250.00 |      20 | t
 UPDATE |  6 | Fone de Ouvido | 280.00 |      15 | t
 INSERT |  7 | Headset Gamer  | 450.00 |       7 | t
(3 rows)
```

`merge_action()` (PG17+) diz o que aconteceu com cada linha.

---

## Inventário: NOT MATCHED BY SOURCE

A contagem física do estoque traz só alguns produtos. Quem foi contado recebe o valor contado; quem **não** apareceu na contagem fica com estoque 0 e sai da venda.

```sql
CREATE TEMP TABLE inventario (
    produto_id integer PRIMARY KEY,
    contado    integer NOT NULL
);

INSERT INTO inventario VALUES (1, 4), (2, 30), (4, 9), (5, 15);
```

```sql
MERGE INTO produtos p
USING inventario i ON i.produto_id = p.id
WHEN MATCHED AND p.estoque = i.contado THEN
    DO NOTHING                                   -- já está certo
WHEN MATCHED THEN
    UPDATE SET estoque = i.contado
WHEN NOT MATCHED BY SOURCE THEN
    UPDATE SET estoque = 0, ativo = false
RETURNING merge_action() AS acao, p.id, p.nome, p.estoque, p.ativo;
```

Resultado:

```text
  acao  | id |      nome      | estoque | ativo 
--------+----+----------------+---------+-------
 UPDATE |  1 | Notebook       |       4 | t
 UPDATE |  4 | Monitor        |       9 | t
 UPDATE |  6 | Fone de Ouvido |       0 | f
 UPDATE |  3 | Teclado        |       0 | f
 UPDATE |  7 | Headset Gamer  |       0 | f
(5 rows)
```

Mouse e SQL na Prática não aparecem: caíram no `DO NOTHING`.

---

## DELETE dentro do MERGE

Pedido 3 sendo conferido: a lista final diz que o Mouse saiu e que o livro agora são 3 unidades.

```sql
MERGE INTO itens_pedido it
USING (VALUES (5, 3)) AS conferido (produto_id, quantidade)
    ON it.pedido_id = 3 AND it.produto_id = conferido.produto_id
WHEN MATCHED THEN
    UPDATE SET quantidade = conferido.quantidade
WHEN NOT MATCHED BY SOURCE AND it.pedido_id = 3 THEN
    DELETE
RETURNING merge_action() AS acao, it.*;
```

Resultado:

```text
  acao  | pedido_id | produto_id | quantidade | preco_unitario 
--------+-----------+------------+------------+----------------
 UPDATE |         3 |          5 |          3 |          90.00
 DELETE |         3 |          2 |          1 |         120.00
(2 rows)
```

O `AND it.pedido_id = 3` no `NOT MATCHED BY SOURCE` é essencial: sem ele, os itens de **todos** os outros pedidos também seriam apagados.

---

## Desfazer

```sql
ROLLBACK;

SELECT id, nome, preco, estoque, ativo FROM produtos ORDER BY id;
```

Resultado:

```text
 id |      nome      |  preco  | estoque | ativo 
----+----------------+---------+---------+-------
  1 | Notebook       | 4500.00 |       5 | t
  2 | Mouse          |  120.00 |      30 | t
  3 | Teclado        |  250.00 |       0 | t
  4 | Monitor        | 1200.00 |       8 | t
  5 | SQL na Prática |   90.00 |      15 | t
  6 | Fone de Ouvido |  300.00 |      10 | f
(6 rows)
```

---

## MERGE ou ON CONFLICT?

| | `INSERT ... ON CONFLICT` | `MERGE` |
|---|---|---|
| Precisa de PK/UNIQUE no alvo | sim | não: a condição do `ON` é livre |
| Pode apagar linhas | não | sim |
| Trata linhas que faltam na origem | não | sim (`NOT MATCHED BY SOURCE`) |
| Seguro com muitos acessos simultâneos | sim, foi feito para isso | pode dar erro de chave duplicada se duas sessões inserirem a mesma linha ao mesmo tempo |

Para "insere ou atualiza um registro", use `ON CONFLICT`. Para sincronizar uma tabela com uma lista, use `MERGE`.
