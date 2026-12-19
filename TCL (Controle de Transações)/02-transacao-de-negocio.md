# 02 — Uma transação de negócio: fechar um pedido

Fechar um pedido mexe em quatro tabelas: `pedidos`, `itens_pedido`, `produtos` (estoque) e `pagamentos`. Se qualquer passo falhar, nenhum dos outros pode ficar gravado. É para isso que serve a transação.

Rode os blocos em ordem, na mesma sessão. No fim do arquivo os dados voltam a ser os do `dados.json`.

> Os exemplos usam `\gset` do psql para guardar o id do pedido novo numa variável (`:pedido_id`). Em outros clientes, use o valor do `RETURNING`.

---

## O pedido que dá certo

Ana (cliente 1) compra 2 Mouses e 1 Monitor com o vendedor Bruno (funcionário 2) e paga no pix.

```sql
BEGIN;

-- 1. o pedido
INSERT INTO pedidos (cliente_id, vendedor_id, status, data)
VALUES (1, 2, 'pago', DATE '2026-12-19')
RETURNING id AS pedido_id \gset

-- 2. os itens, com o preço atual de cada produto
INSERT INTO itens_pedido (pedido_id, produto_id, quantidade, preco_unitario)
SELECT :pedido_id, p.id, c.qtd, p.preco
FROM (VALUES (2, 2), (4, 1)) AS c (produto_id, qtd)
JOIN produtos p ON p.id = c.produto_id;

-- 3. a baixa no estoque
UPDATE produtos p
SET estoque = p.estoque - i.quantidade
FROM itens_pedido i
WHERE i.pedido_id = :pedido_id
  AND i.produto_id = p.id;

-- 4. o pagamento, com o total dos itens
INSERT INTO pagamentos (pedido_id, metodo, valor, data)
SELECT :pedido_id, 'pix', sum(quantidade * preco_unitario), DATE '2026-12-19'
FROM itens_pedido
WHERE pedido_id = :pedido_id;

COMMIT;
```

Conferindo:

```sql
SELECT pedido_id, cliente, vendedor, status, itens, total
FROM v_pedidos_resumo
WHERE pedido_id = :pedido_id;

SELECT metodo, valor FROM pagamentos WHERE pedido_id = :pedido_id;

SELECT id, nome, estoque FROM produtos WHERE id IN (2, 4) ORDER BY id;
```

Resultado:

```text
 pedido_id |  cliente  |  vendedor   | status | itens |  total  
-----------+-----------+-------------+--------+-------+---------
         6 | Ana Souza | Bruno Costa | pago   |     2 | 1440.00
(1 row)

 metodo |  valor  
--------+---------
 pix    | 1440.00
(1 row)

 id |  nome   | estoque 
----+---------+---------
  2 | Mouse   |      28
  4 | Monitor |       7
(2 rows)
```

O id 6 é o próximo da sequence. Se você já rodou outros exemplos que gastaram ids, o número será outro.

---

## O pedido que falha no meio

Caio (cliente 2) quer 1 Mouse e 1 Teclado. O Teclado tem estoque 0, e o `CHECK (estoque >= 0)` barra a baixa:

```sql
BEGIN;

INSERT INTO pedidos (cliente_id, vendedor_id, status, data)
VALUES (2, 3, 'pago', DATE '2026-12-19')
RETURNING id AS pedido_falho \gset

INSERT INTO itens_pedido (pedido_id, produto_id, quantidade, preco_unitario)
SELECT :pedido_falho, p.id, 1, p.preco
FROM produtos p
WHERE p.id IN (2, 3);

UPDATE produtos p
SET estoque = p.estoque - i.quantidade
FROM itens_pedido i
WHERE i.pedido_id = :pedido_falho
  AND i.produto_id = p.id;
```

Resultado:

```text
ERROR:  new row for relation "produtos" violates check constraint "ck_produtos_estoque"
DETAIL:  Failing row contains (3, Teclado, 3, 250.00, -1, {mecanico}, t).
```

Depois de um erro, a transação fica **abortada**: qualquer comando é recusado até o fim dela.

```sql
INSERT INTO pagamentos (pedido_id, metodo, valor) VALUES (:pedido_falho, 'pix', 370.00);
```

Resultado:

```text
ERROR:  current transaction is aborted, commands ignored until end of transaction block
```

E o `COMMIT` não grava nada: o psql responde `ROLLBACK`.

```sql
COMMIT;

SELECT count(*) AS pedido_falho_existe FROM pedidos WHERE id = :pedido_falho;
SELECT id, nome, estoque FROM produtos WHERE id IN (2, 3) ORDER BY id;
```

Resultado:

```text
 pedidos_do_caio 
-----------------
               1
(1 row)

 id |  nome   | estoque 
----+---------+---------
  2 | Mouse   |      28
  3 | Teclado |       0
(2 rows)
```

O pedido e os itens que já tinham sido inseridos sumiram, e o estoque do Mouse (28, depois do pedido da Ana) não mudou.

---

## Um comando sozinho também é atômico

Sem `BEGIN`, um único `UPDATE` que mexe em várias linhas também é tudo ou nada. Aqui o Mouse teria estoque, mas o Teclado não:

```sql
UPDATE produtos SET estoque = estoque - 1 WHERE id IN (2, 3);

SELECT id, nome, estoque FROM produtos WHERE id IN (2, 3) ORDER BY id;
```

Resultado:

```text
ERROR:  new row for relation "produtos" violates check constraint "ck_produtos_estoque"
DETAIL:  Failing row contains (3, Teclado, 3, 250.00, -1, {mecanico}, t).
 id |  nome   | estoque 
----+---------+---------
  2 | Mouse   |      28
  3 | Teclado |       0
(2 rows)
```

---

## Conferir antes de alterar

Em vez de esperar o `CHECK` falhar, a baixa pode ser condicional: o `WHERE estoque >= quantidade` só altera se houver estoque, e o `RETURNING` mostra o que foi alterado. A aplicação compara o número de linhas com o número de itens e decide entre `COMMIT` e `ROLLBACK`.

```sql
BEGIN;

UPDATE produtos p
SET estoque = p.estoque - c.qtd
FROM (VALUES (2, 1), (3, 1)) AS c (produto_id, qtd)
WHERE p.id = c.produto_id
  AND p.estoque >= c.qtd
RETURNING p.id, p.nome, p.estoque;
```

Resultado:

```text
 id | nome  | estoque 
----+-------+---------
  2 | Mouse |      27
(1 row)
```

Uma linha alterada para dois itens pedidos: falta estoque.

```sql
ROLLBACK;
```

---

## Cancelar um pedido

O pedido 2 (2 Monitores, pago no cartão) é cancelado: muda o status, o estoque volta e o pagamento é estornado. No fim, `ROLLBACK` para manter os dados originais.

```sql
BEGIN;

UPDATE pedidos SET status = 'cancelado' WHERE id = 2;

UPDATE produtos p
SET estoque = p.estoque + i.quantidade
FROM itens_pedido i
WHERE i.pedido_id = 2
  AND i.produto_id = p.id
RETURNING p.id, p.nome, p.estoque;

DELETE FROM pagamentos WHERE pedido_id = 2 RETURNING metodo, valor;

ROLLBACK;
```

Resultado:

```text
 id |  nome   | estoque 
----+---------+---------
  4 | Monitor |       9
(1 row)

 metodo |  valor  
--------+---------
 cartao | 2400.00
(1 row)
```

---

## Desfazer o pedido da Ana

O pedido da Ana foi gravado com `COMMIT`. Para voltar ao `dados.json`, outra transação apaga o pedido (os itens e o pagamento vão junto, por `ON DELETE CASCADE`) e devolve o estoque:

```sql
BEGIN;

UPDATE produtos p
SET estoque = p.estoque + i.quantidade
FROM itens_pedido i
WHERE i.pedido_id = :pedido_id
  AND i.produto_id = p.id;

DELETE FROM pedidos WHERE id = :pedido_id;

COMMIT;

SELECT id, nome, estoque FROM produtos WHERE id IN (2, 4) ORDER BY id;
SELECT count(*) AS pedidos FROM pedidos;
```

Resultado:

```text
 id |  nome   | estoque 
----+---------+---------
  2 | Mouse   |      30
  4 | Monitor |       8
(2 rows)

 pedidos 
---------
       5
(1 row)
```
