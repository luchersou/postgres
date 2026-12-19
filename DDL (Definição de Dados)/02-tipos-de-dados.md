# 02 — Tipos de dados

Escolhe o tipo de cada atributo do [entidades.md](../entidades.md) e cria o tipo `status_pedido`.

---

## O tipo de cada atributo

| Atributos | Tipo | Por quê |
|---|---|---|
| `id` de todas as tabelas | `integer` + `IDENTITY` | número gerado pelo banco (arquivo 03) |
| `nome` | `varchar(120)` | texto com limite |
| `email` | `varchar(160)` | texto com limite |
| `cpf` | `char(11)` | sempre 11 dígitos; texto para não perder zeros à esquerda |
| `telefone` | `varchar(20)` | texto: não se faz conta com telefone |
| `estado` | `char(2)` | UF, sempre 2 letras |
| `preco`, `salario`, `valor`, `preco_unitario` | `numeric(10,2)` | dinheiro: exato, 2 casas |
| `estoque`, `quantidade` | `integer` | contagem |
| `tags` | `text[]` | lista de textos |
| `ativo` | `boolean` | sim/não |
| `admitido_em`, `data` | `date` | só a data, sem hora |
| `status` | `status_pedido` (ENUM) | lista fechada de valores |
| `metodo` | `varchar(10)` + `CHECK` | lista fechada, validada por regra (arquivo 04) |

---

## Dinheiro: numeric, nunca float

```sql
SELECT 0.1::double precision + 0.2 AS com_float,
       0.1::numeric          + 0.2 AS com_numeric;
```

Resultado:

```text
      com_float      | com_numeric 
---------------------+-------------
 0.30000000000000004 |         0.3
(1 row)
```

```sql
SELECT 4500.456::numeric(10,2) AS arredonda,     -- 2 casas
       4500.00::numeric(10,2) * 3 AS conta;
```

Resultado:

```text
 arredonda |  conta   
-----------+----------
   4500.46 | 13500.00
(1 row)
```

---

## Texto: char, varchar e text

```sql
SELECT '11122233344'::char(11)       AS cpf,
       'PR'::char(2)                 AS estado,
       'ana@email.com'::varchar(160) AS email,
       length('Notebook'::text)      AS tamanho;
```

Resultado:

```text
     cpf     | estado |     email     | tamanho 
-------------+--------+---------------+---------
 11122233344 | PR     | ana@email.com |       8
(1 row)
```

`varchar(n)` recusa valores maiores que `n` na hora de gravar. `text` não tem limite.

---

## Array: a coluna `tags`

```sql
SELECT ARRAY['trabalho', 'portatil']    AS tags,
       '{trabalho,portatil}'::text[]    AS mesma_coisa,
       'trabalho' = ANY (ARRAY['trabalho', 'portatil']) AS tem_trabalho,
       '{}'::text[]                     AS vazio;
```

Resultado:

```text
        tags         |     mesma_coisa     | tem_trabalho | vazio 
---------------------+---------------------+--------------+-------
 {trabalho,portatil} | {trabalho,portatil} | t            | {}
(1 row)
```

---

## boolean e date

```sql
SELECT 'true'::boolean, 'yes'::boolean, 'f'::boolean;

SELECT '2026-10-05'::date                       AS data,
       '2026-10-05'::date + 30                  AS mais_30_dias,
       '2026-12-10'::date - '2026-10-05'::date  AS dias_entre;
```

Resultado:

```text
 bool | bool | bool 
------+------+------
 t    | t    | f
(1 row)

    data    | mais_30_dias | dias_entre 
------------+--------------+------------
 2026-10-05 | 2026-11-04   |         66
(1 row)
```

---

## ENUM: o tipo de `pedidos.status`

Cria um tipo novo que só aceita os valores listados, na ordem listada.

```sql
CREATE TYPE status_pedido AS ENUM
    ('pendente', 'pago', 'enviado', 'entregue', 'cancelado');

SELECT enum_range(NULL::status_pedido);
SELECT 'pago'::status_pedido < 'entregue'::status_pedido AS pago_vem_antes;
```

Resultado:

```text
                 enum_range                 
--------------------------------------------
 {pendente,pago,enviado,entregue,cancelado}
(1 row)

 pago_vem_antes 
----------------
 t
(1 row)
```

```sql
SELECT 'devolvido'::status_pedido;   -- falha: valor fora da lista
```

Resultado:

```text
ERROR:  invalid input value for enum status_pedido: "devolvido"
LINE 1: SELECT 'devolvido'::status_pedido;
               ^
```

ENUM x `CHECK`: o ENUM é um tipo reutilizável e ordenado; adicionar valor é fácil (`ALTER TYPE ... ADD VALUE`), mas remover não. O `CHECK` (usado em `metodo`) é só uma regra da coluna, simples de trocar.

---

## Descobrir o tipo de um valor

```sql
SELECT pg_typeof(4500.00)          AS preco,
       pg_typeof(30)               AS estoque,
       pg_typeof('{a,b}'::text[])  AS tags,
       pg_typeof(current_date)     AS data;
```

Resultado:

```text
  preco  | estoque |  tags  | data 
---------+---------+--------+------
 numeric | integer | text[] | date
(1 row)
```
