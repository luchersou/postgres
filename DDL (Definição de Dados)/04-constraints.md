# 04 — Constraints

Adiciona às tabelas do arquivo 03 as regras do [entidades.md](../entidades.md): chaves estrangeiras, unicidade e validações.
Tudo com `ALTER TABLE ... ADD CONSTRAINT`; no arquivo 09 as mesmas regras aparecem dentro do `CREATE TABLE`.

| Constraint | Garante |
|---|---|
| `PRIMARY KEY` | identifica a linha: único e não nulo (já criada no arquivo 03) |
| `FOREIGN KEY` | o valor existe na tabela referenciada |
| `UNIQUE` | não há valores repetidos |
| `CHECK` | a condição é verdadeira |
| `NOT NULL` | a coluna sempre tem valor (já criada no arquivo 03) |

---

## FOREIGN KEY: os relacionamentos

O que acontece com os filhos quando o pai é apagado:

| Ação | Efeito | Usada em |
|---|---|---|
| `CASCADE` | apaga os filhos junto | itens e pagamento de um pedido apagado |
| `RESTRICT` | impede apagar o pai | cliente com pedidos, produto já vendido |
| `SET NULL` | deixa a FK vazia | categoria, gerente ou vendedor removido |

```sql
-- auto-relacionamentos: a FK aponta para a própria tabela
ALTER TABLE categorias
    ADD CONSTRAINT fk_categorias_pai
    FOREIGN KEY (categoria_pai_id) REFERENCES categorias (id) ON DELETE SET NULL;

ALTER TABLE funcionarios
    ADD CONSTRAINT fk_funcionarios_gerente
    FOREIGN KEY (gerente_id) REFERENCES funcionarios (id) ON DELETE SET NULL;

ALTER TABLE produtos
    ADD CONSTRAINT fk_produtos_categoria
    FOREIGN KEY (categoria_id) REFERENCES categorias (id) ON DELETE SET NULL;

-- várias constraints num só ALTER TABLE
ALTER TABLE pedidos
    ADD CONSTRAINT fk_pedidos_cliente
        FOREIGN KEY (cliente_id) REFERENCES clientes (id) ON DELETE RESTRICT,
    ADD CONSTRAINT fk_pedidos_vendedor
        FOREIGN KEY (vendedor_id) REFERENCES funcionarios (id) ON DELETE SET NULL;

-- itens_pedido: a tabela do muitos-para-muitos entre pedidos e produtos
ALTER TABLE itens_pedido
    ADD CONSTRAINT fk_itens_pedido
        FOREIGN KEY (pedido_id) REFERENCES pedidos (id) ON DELETE CASCADE,
    ADD CONSTRAINT fk_itens_produto
        FOREIGN KEY (produto_id) REFERENCES produtos (id) ON DELETE RESTRICT;

ALTER TABLE pagamentos
    ADD CONSTRAINT fk_pagamentos_pedido
    FOREIGN KEY (pedido_id) REFERENCES pedidos (id) ON DELETE CASCADE;
```

---

## UNIQUE

```sql
ALTER TABLE categorias ADD CONSTRAINT uq_categorias_nome UNIQUE (nome);

ALTER TABLE clientes
    ADD CONSTRAINT uq_clientes_email UNIQUE (email),
    ADD CONSTRAINT uq_clientes_cpf   UNIQUE (cpf);

-- é este UNIQUE que garante "no máximo um pagamento por pedido" (1:1)
ALTER TABLE pagamentos ADD CONSTRAINT uq_pagamentos_pedido UNIQUE (pedido_id);
```

---

## CHECK

```sql
ALTER TABLE produtos
    ADD CONSTRAINT ck_produtos_preco   CHECK (preco >= 0),
    ADD CONSTRAINT ck_produtos_estoque CHECK (estoque >= 0);   -- nunca negativo

ALTER TABLE clientes
    ADD CONSTRAINT ck_clientes_cpf    CHECK (cpf ~ '^[0-9]{11}$'),      -- só dígitos
    ADD CONSTRAINT ck_clientes_estado CHECK (estado ~ '^[A-Z]{2}$');    -- UF maiúscula

ALTER TABLE funcionarios
    ADD CONSTRAINT ck_funcionarios_salario CHECK (salario > 0),
    ADD CONSTRAINT ck_funcionarios_gerente CHECK (gerente_id <> id);   -- não é gerente de si

ALTER TABLE itens_pedido
    ADD CONSTRAINT ck_itens_quantidade CHECK (quantidade > 0),
    ADD CONSTRAINT ck_itens_preco      CHECK (preco_unitario >= 0);

ALTER TABLE pagamentos
    ADD CONSTRAINT ck_pagamentos_metodo CHECK (metodo IN ('pix', 'cartao', 'boleto')),
    ADD CONSTRAINT ck_pagamentos_valor  CHECK (valor > 0);
```

---

## As regras funcionando

Cada comando abaixo falha; rode um por vez.

```sql
INSERT INTO produtos (nome, preco, estoque) VALUES ('Cabo HDMI', 30, -1);
```

Resultado:

```text
ERROR:  new row for relation "produtos" violates check constraint "ck_produtos_estoque"
DETAIL:  Failing row contains (1, Cabo HDMI, null, 30.00, -1, {}, t).
```

```sql
INSERT INTO pedidos (cliente_id) VALUES (999);   -- cliente 999 não existe
```

Resultado:

```text
ERROR:  insert or update on table "pedidos" violates foreign key constraint "fk_pedidos_cliente"
DETAIL:  Key (cliente_id)=(999) is not present in table "clientes".
```

```sql
INSERT INTO pagamentos (pedido_id, metodo, valor) VALUES (1, 'dinheiro', 10);
```

Resultado:

```text
ERROR:  new row for relation "pagamentos" violates check constraint "ck_pagamentos_metodo"
DETAIL:  Failing row contains (1, 1, dinheiro, 10.00, 2026-12-19).
```

---

## NOT VALID: adicionar regra sem checar as linhas antigas

Em tabela grande, `NOT VALID` cria a regra na hora (vale para linhas novas) e o `VALIDATE` confere as antigas depois, sem travar a tabela.

```sql
ALTER TABLE produtos
    ADD CONSTRAINT ck_produtos_preco_teto CHECK (preco < 100000) NOT VALID;
ALTER TABLE produtos VALIDATE CONSTRAINT ck_produtos_preco_teto;
```

---

## Renomear e remover

```sql
ALTER TABLE produtos RENAME CONSTRAINT ck_produtos_preco_teto TO ck_produtos_preco_maximo;
ALTER TABLE produtos DROP CONSTRAINT ck_produtos_preco_maximo;
ALTER TABLE produtos DROP CONSTRAINT IF EXISTS ck_produtos_preco_maximo;   -- só avisa
```

Resultado:

```text
NOTICE:  constraint "ck_produtos_preco_maximo" of relation "produtos" does not exist, skipping
```

---

## Listar as constraints

`contype`: `p` = PK, `f` = FK, `u` = UNIQUE, `c` = CHECK.

```sql
SELECT conrelid::regclass AS tabela, conname AS nome, contype AS tipo
FROM pg_constraint
WHERE connamespace = 'loja'::regnamespace
  AND contype IN ('p', 'f', 'u', 'c')
ORDER BY tabela, tipo, nome;
```

Resultado:

```text
    tabela    |          nome           | tipo 
--------------+-------------------------+------
 categorias   | fk_categorias_pai       | f
 categorias   | categorias_pkey         | p
 categorias   | uq_categorias_nome      | u
 produtos     | ck_produtos_estoque     | c
 produtos     | ck_produtos_preco       | c
 produtos     | fk_produtos_categoria   | f
 produtos     | produtos_pkey           | p
 clientes     | ck_clientes_cpf         | c
 clientes     | ck_clientes_estado      | c
 clientes     | clientes_pkey           | p
 clientes     | uq_clientes_cpf         | u
 clientes     | uq_clientes_email       | u
 funcionarios | ck_funcionarios_gerente | c
 funcionarios | ck_funcionarios_salario | c
 funcionarios | fk_funcionarios_gerente | f
 funcionarios | funcionarios_pkey       | p
 pedidos      | fk_pedidos_cliente      | f
 pedidos      | fk_pedidos_vendedor     | f
 pedidos      | pedidos_pkey            | p
 itens_pedido | ck_itens_preco          | c
 itens_pedido | ck_itens_quantidade     | c
 itens_pedido | fk_itens_pedido         | f
 itens_pedido | fk_itens_produto        | f
 itens_pedido | itens_pedido_pkey       | p
 pagamentos   | ck_pagamentos_metodo    | c
 pagamentos   | ck_pagamentos_valor     | c
 pagamentos   | fk_pagamentos_pedido    | f
 pagamentos   | pagamentos_pkey         | p
 pagamentos   | uq_pagamentos_pedido    | u
(29 rows)
```
