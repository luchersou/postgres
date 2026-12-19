# 01 — Carga dos dados

Coloca no banco todos os registros do [dados.json](../dados.json).
Rode sempre que quiser os dados de volta ao estado original.

**Pré-requisito:** as tabelas criadas pelo [09-script-completo.md](../DDL%20(Definição%20de%20Dados)/09-script-completo.md) do DDL.

---

## Limpar o que houver

Esvazia as 7 tabelas e zera os contadores de `id` (detalhes no arquivo 08).

```sql
TRUNCATE categorias, produtos, clientes, funcionarios,
         pedidos, itens_pedido, pagamentos
RESTART IDENTITY;
```

---

## Inserir, na ordem das dependências

Quem é referenciado por uma FK entra antes: categorias antes de produtos, clientes e funcionários antes de pedidos, pedidos antes de itens e pagamentos.

```sql
INSERT INTO categorias (id, nome, categoria_pai_id) VALUES
    (1, 'Eletrônicos', NULL),
    (2, 'Informática', 1),
    (3, 'Periféricos', 2),
    (4, 'Livros',      NULL);

INSERT INTO produtos (id, nome, categoria_id, preco, estoque, tags, ativo) VALUES
    (1, 'Notebook',       2, 4500.00,  5, '{trabalho,portatil}', true),
    (2, 'Mouse',          3,  120.00, 30, '{sem-fio}',           true),
    (3, 'Teclado',        3,  250.00,  0, '{mecanico}',          true),
    (4, 'Monitor',        2, 1200.00,  8, '{trabalho}',          true),
    (5, 'SQL na Prática', 4,   90.00, 15, '{banco-de-dados}',    true),
    (6, 'Fone de Ouvido', 1,  300.00, 10, '{}',                  false);

INSERT INTO clientes (id, nome, email, cpf, telefone, cidade, estado, ativo) VALUES
    (1, 'Ana Souza',     'ana@email.com',    '11122233344', '41999990001', 'Curitiba',     'PR', true),
    (2, 'Caio Lima',     'caio@email.com',   '22233344455', NULL,          'São Paulo',    'SP', true),
    (3, 'Júlia Martins', 'julia@email.com',  '33344455566', '41999990003', 'Curitiba',     'PR', true),
    (4, 'Marcos Alves',  'marcos@email.com', '44455566677', NULL,          'Porto Alegre', 'RS', false),
    (5, 'Paula Rocha',   'paula@email.com',  '55566677788', '81999990005', 'Recife',       'PE', true);

-- o gerente (id 1) entra antes dos subordinados
INSERT INTO funcionarios (id, nome, cargo, salario, gerente_id, admitido_em) VALUES
    (1, 'Carla Mendes', 'Gerente',    9000.00, NULL, '2020-03-01'),
    (2, 'Bruno Costa',  'Vendedor',   3500.00, 1,    '2022-06-15'),
    (3, 'Diego Ramos',  'Vendedor',   3200.00, 1,    '2024-01-10'),
    (4, 'Elisa Nunes',  'Estoquista', 2800.00, 1,    '2025-08-04');

INSERT INTO pedidos (id, cliente_id, vendedor_id, status, data) VALUES
    (1, 1, 2, 'entregue',  '2026-10-05'),
    (2, 1, 3, 'pago',      '2026-11-12'),
    (3, 2, 2, 'enviado',   '2026-11-20'),
    (4, 3, 3, 'pendente',  '2026-12-10'),
    (5, 4, 2, 'cancelado', '2026-09-15');

INSERT INTO itens_pedido (pedido_id, produto_id, quantidade, preco_unitario) VALUES
    (1, 1, 1, 4500.00),
    (1, 2, 1,  120.00),
    (2, 4, 2, 1200.00),
    (3, 5, 2,   90.00),
    (3, 2, 1,  120.00),
    (4, 1, 1, 4500.00),
    (5, 3, 1,  250.00);

INSERT INTO pagamentos (id, pedido_id, metodo, valor, data) VALUES
    (1, 1, 'pix',    4620.00, '2026-10-05'),
    (2, 2, 'cartao', 2400.00, '2026-11-12'),
    (3, 3, 'boleto',  300.00, '2026-11-21');
```

---

## Ajustar o contador do IDENTITY

Informar o `id` no INSERT não avança o contador. Sem este passo, o próximo INSERT sem `id` tentaria `id = 1` e daria erro de chave duplicada.

```sql
SELECT setval(pg_get_serial_sequence('categorias',   'id'), max(id)) FROM categorias;
SELECT setval(pg_get_serial_sequence('produtos',     'id'), max(id)) FROM produtos;
SELECT setval(pg_get_serial_sequence('clientes',     'id'), max(id)) FROM clientes;
SELECT setval(pg_get_serial_sequence('funcionarios', 'id'), max(id)) FROM funcionarios;
SELECT setval(pg_get_serial_sequence('pedidos',      'id'), max(id)) FROM pedidos;
SELECT setval(pg_get_serial_sequence('pagamentos',   'id'), max(id)) FROM pagamentos;
```

Resultado:

```text
 setval 
--------
      4
(1 row)

 setval 
--------
      6
(1 row)

 setval 
--------
      5
(1 row)

 setval 
--------
      4
(1 row)

 setval 
--------
      5
(1 row)

 setval 
--------
      3
(1 row)
```

---

## Conferir

```sql
SELECT 'categorias' AS tabela, count(*) AS linhas FROM categorias
UNION ALL SELECT 'produtos',     count(*) FROM produtos
UNION ALL SELECT 'clientes',     count(*) FROM clientes
UNION ALL SELECT 'funcionarios', count(*) FROM funcionarios
UNION ALL SELECT 'pedidos',      count(*) FROM pedidos
UNION ALL SELECT 'itens_pedido', count(*) FROM itens_pedido
UNION ALL SELECT 'pagamentos',   count(*) FROM pagamentos;
```

Resultado:

```text
    tabela    | linhas 
--------------+--------
 categorias   |      4
 produtos     |      6
 clientes     |      5
 funcionarios |      4
 pedidos      |      5
 itens_pedido |      7
 pagamentos   |      3
(7 rows)
```

```sql
-- próximo id que cada tabela vai gerar
SELECT sequencename, last_value + 1 AS proximo_id
FROM pg_sequences
WHERE schemaname = 'loja'
ORDER BY sequencename;
```

Resultado:

```text
    sequencename     | proximo_id 
---------------------+------------
 categorias_id_seq   |          5
 clientes_id_seq     |          6
 funcionarios_id_seq |          5
 pagamentos_id_seq   |          4
 pedidos_id_seq      |          6
 produtos_id_seq     |          7
(6 rows)
```
