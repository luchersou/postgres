# 05 — ALTER TABLE

Muda tabelas que já existem: colunas, tipos, defaults, nomes.

No Postgres, DDL roda dentro de transação. Por isso este arquivo começa com `BEGIN` e termina com `ROLLBACK`: você testa tudo e as tabelas voltam como estavam. Rode os blocos em ordem, na mesma sessão.

```sql
BEGIN;
```

---

## Adicionar coluna

```sql
ALTER TABLE clientes ADD COLUMN data_nascimento date;
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS data_nascimento date;   -- só avisa

-- com DEFAULT: as linhas que já existem recebem o valor
ALTER TABLE produtos ADD COLUMN descricao text NOT NULL DEFAULT '';

-- várias de uma vez
ALTER TABLE pedidos
    ADD COLUMN observacao text,
    ADD COLUMN frete      numeric(8,2) NOT NULL DEFAULT 0;
```

Resultado:

```text
NOTICE:  column "data_nascimento" of relation "clientes" already exists, skipping
```

---

## Renomear coluna e tabela

```sql
ALTER TABLE pedidos RENAME COLUMN data TO criado_em;
ALTER TABLE itens_pedido RENAME TO pedido_itens;
ALTER TABLE pedido_itens RENAME TO itens_pedido;
```

---

## Mudar o tipo

```sql
-- conversão automática
ALTER TABLE clientes ALTER COLUMN telefone TYPE varchar(30);
ALTER TABLE funcionarios ALTER COLUMN salario TYPE numeric(12,2);

-- USING: diz como converter. Aqui metodo deixa de ser texto + CHECK e vira ENUM
CREATE TYPE metodo_pagamento AS ENUM ('pix', 'cartao', 'boleto');

ALTER TABLE pagamentos DROP CONSTRAINT ck_pagamentos_metodo;
ALTER TABLE pagamentos
    ALTER COLUMN metodo TYPE metodo_pagamento USING metodo::metodo_pagamento;
```

---

## DEFAULT e NOT NULL

```sql
ALTER TABLE clientes ALTER COLUMN cidade SET DEFAULT 'Não informada';
ALTER TABLE clientes ALTER COLUMN cidade DROP DEFAULT;

ALTER TABLE produtos ALTER COLUMN estoque SET DEFAULT 1;

-- SET NOT NULL confere as linhas que já existem: todo produto tem categoria
ALTER TABLE produtos ALTER COLUMN categoria_id SET NOT NULL;
ALTER TABLE produtos ALTER COLUMN categoria_id DROP NOT NULL;
```

Com os dados do `dados.json`, `SET NOT NULL` em `clientes.telefone` falharia: Caio e Marcos não têm telefone.

Mudar o tipo de uma coluna usada por uma view (como `itens_pedido.quantidade`, depois do arquivo 07) também falha: é preciso apagar a view, alterar e recriar.

---

## Constraints e ENUM

```sql
ALTER TABLE clientes ADD CONSTRAINT ck_clientes_nome CHECK (length(nome) >= 3);
ALTER TABLE clientes DROP CONSTRAINT ck_clientes_nome;

-- novo valor no ENUM, numa posição escolhida
ALTER TYPE status_pedido ADD VALUE 'devolvido' AFTER 'entregue';
```

O valor novo de um ENUM só pode ser usado depois do `COMMIT`. Dentro desta transação, até um `SELECT enum_range(...)` daria erro.

---

## Remover coluna

```sql
ALTER TABLE clientes DROP COLUMN data_nascimento;
ALTER TABLE clientes DROP COLUMN IF EXISTS data_nascimento;   -- só avisa
```

Resultado:

```text
NOTICE:  column "data_nascimento" of relation "clientes" does not exist, skipping
```

---

## Ver o resultado e desfazer

```sql
SELECT column_name, data_type, column_default
FROM information_schema.columns
WHERE table_schema = 'loja' AND table_name = 'pedidos'
ORDER BY ordinal_position;
```

Resultado:

```text
 column_name |  data_type   |      column_default       
-------------+--------------+---------------------------
 id          | integer      | 
 cliente_id  | integer      | 
 vendedor_id | integer      | 
 status      | USER-DEFINED | 'pendente'::status_pedido
 criado_em   | date         | CURRENT_DATE
 observacao  | text         | 
 frete       | numeric      | 0
(7 rows)
```

```sql
ROLLBACK;

SELECT column_name, data_type, column_default
FROM information_schema.columns
WHERE table_schema = 'loja' AND table_name = 'pedidos'
ORDER BY ordinal_position;
```

Resultado:

```text
 column_name |  data_type   |      column_default       
-------------+--------------+---------------------------
 id          | integer      | 
 cliente_id  | integer      | 
 vendedor_id | integer      | 
 status      | USER-DEFINED | 'pendente'::status_pedido
 data        | date         | CURRENT_DATE
(5 rows)
```

Tudo voltou: sem `observacao`, sem `frete` e com `data` no lugar de `criado_em`.
