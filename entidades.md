# Entidades

Base conceitual compartilhada por todos os exemplos (DDL, DML, DQL, DCL e TCL).
Os dados de exemplo estão em `dados.json`.

---

## categorias

Agrupa os produtos. Uma categoria pode estar dentro de outra.

| Atributo | Descrição |
|---|---|
| `id` | Identificador da categoria |
| `nome` | Nome da categoria |
| `categoria_pai_id` | Categoria que contém esta (vazio se for raiz) |

---

## produtos

Itens vendidos pela loja.

| Atributo | Descrição |
|---|---|
| `id` | Identificador do produto |
| `nome` | Nome do produto |
| `categoria_id` | Categoria do produto |
| `preco` | Preço atual |
| `estoque` | Quantidade disponível (nunca negativa) |
| `tags` | Lista de palavras-chave |
| `ativo` | Se o produto está à venda |

---

## clientes

Pessoas que compram na loja.

| Atributo | Descrição |
|---|---|
| `id` | Identificador do cliente |
| `nome` | Nome completo |
| `email` | E-mail (único) |
| `cpf` | CPF (único) |
| `telefone` | Telefone (opcional) |
| `cidade` | Cidade |
| `estado` | UF |
| `ativo` | Se o cadastro está ativo |

---

## funcionarios

Equipe da loja. Um funcionário pode ter um gerente, que também é funcionário.

| Atributo | Descrição |
|---|---|
| `id` | Identificador do funcionário |
| `nome` | Nome completo |
| `cargo` | Cargo |
| `salario` | Salário (dado sensível) |
| `gerente_id` | Gerente direto (vazio se não tiver) |
| `admitido_em` | Data de admissão |

---

## pedidos

Compra feita por um cliente, atendida por um vendedor.

| Atributo | Descrição |
|---|---|
| `id` | Identificador do pedido |
| `cliente_id` | Cliente que comprou |
| `vendedor_id` | Funcionário que vendeu |
| `status` | `pendente`, `pago`, `enviado`, `entregue` ou `cancelado` |
| `data` | Data do pedido |

---

## itens_pedido

Produtos de cada pedido.

| Atributo | Descrição |
|---|---|
| `pedido_id` | Pedido ao qual o item pertence |
| `produto_id` | Produto comprado |
| `quantidade` | Quantidade comprada |
| `preco_unitario` | Preço do produto no momento da compra |

---

## pagamentos

Pagamento de um pedido. Cada pedido tem no máximo um pagamento.

| Atributo | Descrição |
|---|---|
| `id` | Identificador do pagamento |
| `pedido_id` | Pedido pago |
| `metodo` | `pix`, `cartao` ou `boleto` |
| `valor` | Valor pago |
| `data` | Data do pagamento |

---

## Relacionamentos

| Relação | Tipo |
|---|---|
| categorias → categorias | Uma categoria pode ter várias subcategorias |
| categorias → produtos | Uma categoria tem vários produtos |
| clientes → pedidos | Um cliente faz vários pedidos |
| funcionarios → pedidos | Um vendedor atende vários pedidos |
| funcionarios → funcionarios | Um gerente tem vários subordinados |
| pedidos ↔ produtos | Muitos para muitos, via `itens_pedido` |
| pedidos → pagamentos | Um pedido tem no máximo um pagamento |