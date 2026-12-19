# 05 — Upsert: INSERT ... ON CONFLICT

Insere a linha e, se ela já existir (conflito numa PK ou UNIQUE), faz outra coisa: ignora ou atualiza.

Tudo roda dentro de `BEGIN ... ROLLBACK`: no fim, os dados voltam a ser os do `dados.json`. Rode os blocos em ordem, na mesma sessão.

```sql
BEGIN;
```

---

## DO NOTHING: ignora se já existe

O email `ana@email.com` já está cadastrado: nada é inserido e nenhum erro acontece.

```sql
INSERT INTO clientes (nome, email, cpf, cidade, estado)
VALUES ('Ana S.', 'ana@email.com', '11122233344', 'Curitiba', 'PR')
ON CONFLICT DO NOTHING
RETURNING id;
```

Resultado:

```text
 id 
----
(0 rows)
```

Com várias linhas, só as novas entram:

```sql
INSERT INTO categorias (nome) VALUES ('Livros'), ('Games')
ON CONFLICT (nome) DO NOTHING
RETURNING id, nome;
```

Resultado:

```text
 id | nome  
----+-------
  6 | Games
(1 row)
```

Games recebeu o id 6, não o 5: o 5 foi gerado para "Livros" e descartado no conflito (veja o fim do arquivo).

---

## DO UPDATE: atualiza se já existe

`EXCLUDED` é a linha que você tentou inserir. Aqui o cadastro do Caio (mesmo CPF) é atualizado com o telefone e a cidade novos.

```sql
INSERT INTO clientes (nome, email, cpf, telefone, cidade, estado)
VALUES ('Caio Lima', 'caio@email.com', '22233344455', '11977776666', 'Campinas', 'SP')
ON CONFLICT (cpf) DO UPDATE
SET telefone = EXCLUDED.telefone,
    cidade   = EXCLUDED.cidade
RETURNING id, nome, telefone, cidade;
```

Resultado:

```text
 id |   nome    |  telefone   |  cidade  
----+-----------+-------------+----------
  2 | Caio Lima | 11977776666 | Campinas
(1 row)
```

O alvo também pode ser o nome da constraint:

```sql
INSERT INTO clientes (nome, email, cpf, cidade, estado)
VALUES ('Paula R. Rocha', 'paula@email.com', '55566677788', 'Recife', 'PE')
ON CONFLICT ON CONSTRAINT uq_clientes_email DO UPDATE
SET nome = EXCLUDED.nome
RETURNING id, nome, email;
```

Resultado:

```text
 id |      nome      |      email      
----+----------------+-----------------
  5 | Paula R. Rocha | paula@email.com
(1 row)
```

---

## Somar em vez de substituir: item repetido no pedido

O pedido 2 já tem 2 monitores. Adicionar mais 1 soma na quantidade, em vez de dar erro de PK (`pedido_id`, `produto_id`).

```sql
INSERT INTO itens_pedido (pedido_id, produto_id, quantidade, preco_unitario)
VALUES (2, 4, 1, 1200.00)
ON CONFLICT (pedido_id, produto_id) DO UPDATE
SET quantidade = itens_pedido.quantidade + EXCLUDED.quantidade
RETURNING *;
```

Resultado:

```text
 pedido_id | produto_id | quantidade | preco_unitario 
-----------+------------+------------+----------------
         2 |          4 |          3 |        1200.00
(1 row)
```

---

## DO UPDATE ... WHERE: atualiza só se valer a pena

Tabela de preços chegando: só aplica o preço novo se for **menor** que o atual. O Mouse baixa; o Teclado (que ficaria mais caro) não muda e não aparece no `RETURNING`.

```sql
INSERT INTO produtos (id, nome, preco) VALUES
    (2, 'Mouse',   99.90),
    (3, 'Teclado', 300.00)
ON CONFLICT (id) DO UPDATE
SET preco = EXCLUDED.preco
WHERE EXCLUDED.preco < produtos.preco
RETURNING id, nome, preco;
```

Resultado:

```text
 id | nome  | preco 
----+-------+-------
  2 | Mouse | 99.90
(1 row)
```

---

## Desfazer

```sql
ROLLBACK;

SELECT id, nome, telefone, cidade FROM clientes ORDER BY id;
```

Resultado:

```text
 id |     nome      |  telefone   |    cidade    
----+---------------+-------------+--------------
  1 | Ana Souza     | 41999990001 | Curitiba
  2 | Caio Lima     |             | São Paulo
  3 | Júlia Martins | 41999990003 | Curitiba
  4 | Marcos Alves  |             | Porto Alegre
  5 | Paula Rocha   | 81999990005 | Recife
(5 rows)
```

---

## Erros comuns

Fora da transação; rode um por vez.

```sql
-- a mesma linha duas vezes no mesmo comando
INSERT INTO clientes (nome, email, cpf, cidade, estado) VALUES
    ('Caio A', 'caio@email.com', '22233344455', 'São Paulo', 'SP'),
    ('Caio B', 'caio@email.com', '22233344455', 'São Paulo', 'SP')
ON CONFLICT (cpf) DO UPDATE SET nome = EXCLUDED.nome;
```

Resultado:

```text
ERROR:  ON CONFLICT DO UPDATE command cannot affect row a second time
HINT:  Ensure that no rows proposed for insertion within the same command have duplicate constrained values.
```

```sql
-- o alvo do ON CONFLICT precisa ser uma PK ou UNIQUE
INSERT INTO clientes (nome, email, cpf, cidade, estado)
VALUES ('Ana', 'ana2@email.com', '12312312312', 'Curitiba', 'PR')
ON CONFLICT (nome) DO NOTHING;
```

Resultado:

```text
ERROR:  there is no unique or exclusion constraint matching the ON CONFLICT specification
```

---

## Mesmo com DO NOTHING, o id é consumido

O `id` é gerado antes de o Postgres descobrir o conflito. Por isso, upserts frequentes deixam "buracos" na numeração. Isso é normal e não é um problema: o `id` não precisa ser sequencial sem falhas.
