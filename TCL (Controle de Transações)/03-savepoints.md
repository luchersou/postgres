# 03 — Savepoints

Um `SAVEPOINT` marca um ponto dentro da transação. `ROLLBACK TO` volta até ele sem perder o que veio antes, e a transação continua.

Rode os blocos em ordem, na mesma sessão. Todas as transações terminam em `ROLLBACK`: os dados não mudam.

| Comando | Efeito |
|---|---|
| `SAVEPOINT nome` | marca o ponto |
| `ROLLBACK TO [SAVEPOINT] nome` | desfaz tudo depois do ponto; o ponto continua existindo |
| `RELEASE [SAVEPOINT] nome` | esquece o ponto; o que foi feito depois dele **fica** |

---

## Desfazer só uma parte

Paula (cliente 5) monta um pedido. O primeiro item fica; o segundo é trocado.

```sql
BEGIN;

INSERT INTO pedidos (cliente_id, vendedor_id, data)
VALUES (5, 3, DATE '2026-12-19')
RETURNING id AS pedido_id \gset

INSERT INTO itens_pedido VALUES (:pedido_id, 5, 1, 90.00);    -- SQL na Prática

SAVEPOINT segundo_item;

INSERT INTO itens_pedido VALUES (:pedido_id, 4, 1, 1200.00);  -- Monitor

SELECT produto_id, quantidade FROM itens_pedido WHERE pedido_id = :pedido_id;
```

Resultado:

```text
 produto_id | quantidade 
------------+------------
          5 |          1
          4 |          1
(2 rows)
```

Paula desistiu do Monitor e quer um Mouse:

```sql
ROLLBACK TO segundo_item;

INSERT INTO itens_pedido VALUES (:pedido_id, 2, 1, 120.00);   -- Mouse

SELECT produto_id, quantidade FROM itens_pedido WHERE pedido_id = :pedido_id;
```

Resultado:

```text
 produto_id | quantidade 
------------+------------
          5 |          1
          2 |          1
(2 rows)
```

```sql
ROLLBACK;
```

---

## A transação abortada

Sem savepoint, um erro estraga a transação inteira:

```sql
BEGIN;

UPDATE produtos SET estoque = estoque - 1 WHERE id = 2;   -- Mouse: ok
UPDATE produtos SET estoque = estoque - 1 WHERE id = 3;   -- Teclado: estoque 0
SELECT estoque FROM produtos WHERE id = 2;
```

Resultado:

```text
ERROR:  new row for relation "produtos" violates check constraint "ck_produtos_estoque"
DETAIL:  Failing row contains (3, Teclado, 3, 250.00, -1, {mecanico}, t).
ERROR:  current transaction is aborted, commands ignored until end of transaction block
```

A única saída é `ROLLBACK` (ou `COMMIT`, que vira `ROLLBACK`). A baixa do Mouse se perde junto.

```sql
ROLLBACK;
```

---

## Savepoint para tentar e seguir em frente

Com um savepoint antes do comando arriscado, o erro desfaz só aquele comando:

```sql
BEGIN;

UPDATE produtos SET estoque = estoque - 1 WHERE id = 2;   -- Mouse: ok

SAVEPOINT baixa_teclado;
UPDATE produtos SET estoque = estoque - 1 WHERE id = 3;   -- Teclado: erro
```

Resultado:

```text
ERROR:  new row for relation "produtos" violates check constraint "ck_produtos_estoque"
DETAIL:  Failing row contains (3, Teclado, 3, 250.00, -1, {mecanico}, t).
```

```sql
ROLLBACK TO baixa_teclado;

SELECT id, nome, estoque FROM produtos WHERE id IN (2, 3) ORDER BY id;
```

Resultado:

```text
 id |  nome   | estoque 
----+---------+---------
  2 | Mouse   |      29
  3 | Teclado |       0
(2 rows)
```

A transação voltou a funcionar e a baixa do Mouse continua lá. É assim que aplicações tratam erros esperados (chave duplicada, estoque insuficiente) sem perder o resto do trabalho.

```sql
ROLLBACK;
```

---

## RELEASE e savepoints aninhados

```sql
BEGIN;

UPDATE clientes SET telefone = '1' WHERE id = 2;
SAVEPOINT a;
UPDATE clientes SET telefone = '2' WHERE id = 2;
SAVEPOINT b;
UPDATE clientes SET telefone = '3' WHERE id = 2;

RELEASE b;                  -- esquece o ponto b; o telefone '3' fica
SELECT telefone FROM clientes WHERE id = 2;

ROLLBACK TO a;              -- volta para antes do '2'
SELECT telefone FROM clientes WHERE id = 2;
```

Resultado:

```text
 telefone 
----------
 3
(1 row)

 telefone 
----------
 1
(1 row)
```

Voltar para um ponto apaga os pontos criados depois dele:

```sql
SAVEPOINT c;
ROLLBACK TO a;
ROLLBACK TO c;
```

Resultado:

```text
ERROR:  savepoint "c" does not exist
```

```sql
ROLLBACK;
```

Um nome pode ser reutilizado: `ROLLBACK TO` e `RELEASE` usam o savepoint mais recente com aquele nome.

---

## ON_ERROR_ROLLBACK do psql

No psql, `\set ON_ERROR_ROLLBACK on` cria um savepoint escondido antes de **cada** comando. Um erro desfaz só o comando que falhou, e a transação segue. Útil para digitar comandos à mão sem perder tudo num erro de digitação.

```sql
\set ON_ERROR_ROLLBACK on

BEGIN;
UPDATE produtos SET estoque = estoque - 1 WHERE id = 2;
UPDATE produtos SET estoque = estoque - 1 WHERE id = 3;   -- erro, mas não aborta
SELECT id, nome, estoque FROM produtos WHERE id IN (2, 3) ORDER BY id;
ROLLBACK;

\set ON_ERROR_ROLLBACK off
```

Resultado:

```text
ERROR:  new row for relation "produtos" violates check constraint "ck_produtos_estoque"
DETAIL:  Failing row contains (3, Teclado, 3, 250.00, -1, {mecanico}, t).
 id |  nome   | estoque 
----+---------+---------
  2 | Mouse   |      29
  3 | Teclado |       0
(2 rows)
```

| Valor | Comportamento |
|---|---|
| `off` (padrão) | um erro aborta a transação |
| `on` | sempre usa o savepoint escondido |
| `interactive` | só quando você está digitando, não ao rodar um arquivo com `-f` |

Para colocar no `~/.psqlrc`, o mais comum é `\set ON_ERROR_ROLLBACK interactive`.

---

## Savepoints têm custo

Cada savepoint é uma subtransação. Milhares dentro da mesma transação (por exemplo, um laço que cria um savepoint por linha) deixam o banco mais lento. Use para tratar erros pontuais, não como hábito em toda linha.
