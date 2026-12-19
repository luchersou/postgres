# 05 — Locks de linha: SELECT ... FOR UPDATE

`SELECT ... FOR UPDATE` trava as linhas lidas até o fim da transação. Quem tentar alterar ou travar as mesmas linhas **espera**.

**Como rodar:** abra **dois terminais** do psql no banco `loja`. Rode cada bloco no terminal indicado (`-- Sessão A` ou `-- Sessão B`), na ordem do arquivo. Quando um bloco "fica esperando", o terminal não responde até a outra sessão terminar a transação. No fim, os dados voltam a ser os do `dados.json`.

---

## Reservar o estoque antes de vender

A sessão A trava o Notebook, confere o estoque e só então vende:

```sql
-- Sessão A
BEGIN;
SELECT id, nome, estoque FROM produtos WHERE id = 1 FOR UPDATE;
```

Resultado:

```text
 id |   nome   | estoque 
----+----------+---------
  1 | Notebook |       5
(1 row)
```

Outra venda do mesmo produto chega ao mesmo tempo. A sessão B **fica esperando**; o resultado abaixo só aparece depois do `COMMIT` da sessão A, no passo seguinte:

```sql
-- Sessão B
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1 RETURNING estoque;
```

Resultado:

```text
 estoque 
---------
       3
(1 row)
```

A sessão A termina a venda:

```sql
-- Sessão A
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1;
COMMIT;
```

No mesmo instante do `COMMIT`, a sessão B destrava e faz a conta sobre o estoque **novo**: 5 → 4 (A) → 3 (B). Duas vendas, duas baixas.

---

## Leitura comum nunca espera

Um `SELECT` sem `FOR UPDATE` não trava e não é travado: ele lê a última versão gravada.

```sql
-- Sessão A
BEGIN;
UPDATE produtos SET estoque = 0 WHERE id = 1;    -- ainda não gravado
```

```sql
-- Sessão B
SELECT estoque FROM produtos WHERE id = 1;        -- responde na hora, com o valor antigo
```

Resultado:

```text
 estoque 
---------
       3
(1 row)
```

```sql
-- Sessão A
ROLLBACK;
```

---

## NOWAIT: não esperar, dar erro

```sql
-- Sessão A
BEGIN;
SELECT id, nome FROM clientes WHERE id = 1 FOR UPDATE;
```

Resultado:

```text
 id |   nome    
----+-----------
  1 | Ana Souza
(1 row)
```

```sql
-- Sessão B
SELECT id, nome FROM clientes WHERE id = 1 FOR UPDATE NOWAIT;
```

Resultado:

```text
ERROR:  could not obtain lock on row in relation "clientes"
```

Útil em telas: em vez de travar o usuário, avisa "registro em uso por outra pessoa".

```sql
-- Sessão A
ROLLBACK;
```

---

## SKIP LOCKED: fila de trabalho

Dois robôs processam os pedidos que ainda não foram enviados (`pendente` ou `pago`). Cada um pega o próximo pedido **livre**, pulando os que o outro já pegou.

```sql
-- Sessão A
BEGIN;
SELECT id, status FROM pedidos
WHERE status IN ('pendente', 'pago')
ORDER BY data
LIMIT 1
FOR UPDATE SKIP LOCKED;
```

Resultado:

```text
 id | status 
----+--------
  2 | pago
(1 row)
```

```sql
-- Sessão B
BEGIN;
SELECT id, status FROM pedidos
WHERE status IN ('pendente', 'pago')
ORDER BY data
LIMIT 1
FOR UPDATE SKIP LOCKED;
```

Resultado:

```text
 id |  status  
----+----------
  4 | pendente
(1 row)
```

O mesmo comando, pedidos diferentes, ninguém esperou. Um terceiro robô não encontraria nada livre e receberia `(0 rows)`.

Cada robô processa o seu pedido e dá `COMMIT`. Aqui, `ROLLBACK` para não alterar nada:

```sql
-- Sessão A
ROLLBACK;
```

```sql
-- Sessão B
ROLLBACK;
```

---

## Os quatro modos de lock de linha

| Modo | Usado por | Bloqueia |
|---|---|---|
| `FOR UPDATE` | `DELETE`, `UPDATE` que muda uma chave | todos os outros modos |
| `FOR NO KEY UPDATE` | `UPDATE` comum | `FOR UPDATE`, `FOR NO KEY UPDATE`, `FOR SHARE` |
| `FOR SHARE` | leitura que não pode ver a linha mudar | `FOR UPDATE`, `FOR NO KEY UPDATE` |
| `FOR KEY SHARE` | FKs: inserir um item trava o produto referenciado | só `FOR UPDATE` |

Por isso inserir itens de pedido não bloqueia a alteração de preço do produto (`FOR KEY SHARE` × `FOR NO KEY UPDATE`), mas bloqueia apagar o produto (`FOR UPDATE`).

`FOR SHARE`: vários podem ler e travar juntos, ninguém altera.

```sql
-- Sessão A
BEGIN;
SELECT id, nome FROM clientes WHERE id = 2 FOR SHARE;
```

Resultado:

```text
 id |   nome    
----+-----------
  2 | Caio Lima
(1 row)
```

O `SELECT` da sessão B responde na hora; o `UPDATE` fica esperando até o `COMMIT` da sessão A, no passo seguinte:

```sql
-- Sessão B
BEGIN;
SELECT id, nome FROM clientes WHERE id = 2 FOR SHARE;
UPDATE clientes SET telefone = '11900000000' WHERE id = 2 RETURNING telefone;
```

Resultado:

```text
 id |   nome    
----+-----------
  2 | Caio Lima
(1 row)

  telefone   
-------------
 11900000000
(1 row)
```

```sql
-- Sessão A
COMMIT;
```

```sql
-- Sessão B
ROLLBACK;
SELECT telefone FROM clientes WHERE id = 2;
```

Resultado:

```text
 telefone 
----------
 
(1 row)
```

---

## Travar linhas de um JOIN

Com várias tabelas, `FOR UPDATE OF` escolhe qual travar:

```sql
-- Sessão A
BEGIN;
SELECT p.id, p.status, c.nome
FROM pedidos p
JOIN clientes c ON c.id = p.cliente_id
WHERE p.id = 4
FOR UPDATE OF p;            -- trava o pedido, não o cliente
```

Resultado:

```text
 id |  status  |     nome      
----+----------+---------------
  4 | pendente | Júlia Martins
(1 row)
```

```sql
-- Sessão B
SELECT nome FROM clientes WHERE id = 3 FOR UPDATE NOWAIT;   -- cliente livre
SELECT id FROM pedidos WHERE id = 4 FOR UPDATE NOWAIT;      -- pedido travado
```

Resultado:

```text
     nome      
---------------
 Júlia Martins
(1 row)

ERROR:  could not obtain lock on row in relation "pedidos"
```

```sql
-- Sessão A
ROLLBACK;
```

---

## Limpar

```sql
-- Sessão A
UPDATE produtos SET estoque = 5 WHERE id = 1;
SELECT id, nome, estoque FROM produtos WHERE id = 1;
```

Resultado:

```text
 id |   nome   | estoque 
----+----------+---------
  1 | Notebook |       5
(1 row)
```
