# 09 — COPY: importar e exportar CSV

`COPY` move muitas linhas de uma vez entre uma tabela e um arquivo (ou a tela). Para cargas grandes, é muito mais rápido que vários `INSERT`.

| Comando | Onde fica o arquivo | Quem pode usar |
|---|---|---|
| `COPY ... TO/FROM 'arquivo'` | no **servidor** do banco | superusuário ou roles `pg_read_server_files` / `pg_write_server_files` |
| `COPY ... TO STDOUT / FROM STDIN` | na tela / no que você colar | qualquer um com permissão na tabela |
| `\copy ... TO/FROM 'arquivo'` (psql) | no **seu computador** | qualquer um com permissão na tabela |

No dia a dia, o `\copy` do psql é o mais prático: lê e grava arquivos na sua máquina.

Tudo roda dentro de `BEGIN ... ROLLBACK`: no fim, os dados voltam a ser os do `dados.json`. Rode os blocos em ordem, na mesma sessão do **psql**.

```sql
BEGIN;
```

---

## Exportar para a tela

```sql
COPY produtos (id, nome, preco, estoque) TO STDOUT WITH (FORMAT csv, HEADER);
```

Resultado:

```text
id,nome,preco,estoque
1,Notebook,4500.00,5
2,Mouse,120.00,30
3,Teclado,250.00,0
4,Monitor,1200.00,8
5,SQL na Prática,90.00,15
6,Fone de Ouvido,300.00,10
```

Exportar o resultado de uma consulta, com `;` como separador (o padrão do Excel em português):

```sql
COPY (
    SELECT c.nome, count(p.id) AS pedidos
    FROM clientes c
    LEFT JOIN pedidos p ON p.cliente_id = c.id
    GROUP BY c.nome
    ORDER BY c.nome
) TO STDOUT WITH (FORMAT csv, HEADER, DELIMITER ';');
```

Resultado:

```text
nome;pedidos
Ana Souza;2
Caio Lima;1
Júlia Martins;1
Marcos Alves;1
Paula Rocha;0
```

---

## Exportar para um arquivo e importar de volta

`\copy` é comando do psql: vai numa linha só e não termina com `;`. O arquivo é criado na pasta em que o psql foi aberto. `\! cat` mostra o conteúdo (no Windows: `\! type produtos.csv`).

```sql
\copy produtos TO 'produtos.csv' WITH (FORMAT csv, HEADER)
\! cat produtos.csv
```

Resultado:

```text
id,nome,categoria_id,preco,estoque,tags,ativo
1,Notebook,2,4500.00,5,"{trabalho,portatil}",t
2,Mouse,3,120.00,30,{sem-fio},t
3,Teclado,3,250.00,0,{mecanico},t
4,Monitor,2,1200.00,8,{trabalho},t
5,SQL na Prática,4,90.00,15,{banco-de-dados},t
6,Fone de Ouvido,1,300.00,10,{},f
```

```sql
CREATE TEMP TABLE produtos_import (LIKE produtos);

\copy produtos_import FROM 'produtos.csv' WITH (FORMAT csv, HEADER)

SELECT id, nome, preco, tags FROM produtos_import ORDER BY id;
```

Resultado:

```text
 id |      nome      |  preco  |        tags         
----+----------------+---------+---------------------
  1 | Notebook       | 4500.00 | {trabalho,portatil}
  2 | Mouse          |  120.00 | {sem-fio}
  3 | Teclado        |  250.00 | {mecanico}
  4 | Monitor        | 1200.00 | {trabalho}
  5 | SQL na Prática |   90.00 | {banco-de-dados}
  6 | Fone de Ouvido |  300.00 | {}
(6 rows)
```

---

## Importar colando os dados (FROM STDIN)

O CSV vai logo abaixo do comando e termina com uma linha `\.`. As colunas que ficarem de fora (`id`, `ativo`) recebem o `DEFAULT`. Campo vazio vira `NULL`.

```sql
COPY produtos (nome, categoria_id, preco, estoque, tags) FROM STDIN WITH (FORMAT csv, HEADER);
nome,categoria_id,preco,estoque,tags
Headset Gamer,3,450.00,7,"{gamer,audio}"
Cadeira Ergonômica,,1890.00,2,{trabalho}
\.

SELECT id, nome, categoria_id, preco, estoque, tags FROM produtos WHERE id > 6;
```

Resultado:

```text
 id |        nome        | categoria_id |  preco  | estoque |     tags      
----+--------------------+--------------+---------+---------+---------------
  7 | Headset Gamer      |            3 |  450.00 |       7 | {gamer,audio}
  8 | Cadeira Ergonômica |              | 1890.00 |       2 | {trabalho}
(2 rows)
```

---

## Pular linhas com erro: ON_ERROR ignore (PG17+)

Por padrão, uma linha com erro cancela o `COPY` inteiro. Com `ON_ERROR ignore`, linhas com valor de tipo inválido são puladas e o resto entra. (Violação de constraint, como estoque negativo, ainda cancela tudo.)

```sql
COPY produtos (nome, preco, estoque) FROM STDIN WITH (FORMAT csv, ON_ERROR ignore, LOG_VERBOSITY verbose);
Pendrive 64GB,59.90,40
Cabo USB-C,abc,10
Hub USB,89.00,muitos
\.

SELECT id, nome, preco, estoque FROM produtos WHERE id > 8;
```

Resultado:

```text
NOTICE:  skipping row due to data type incompatibility at line 2 for column "preco": "abc"
NOTICE:  skipping row due to data type incompatibility at line 3 for column "estoque": "muitos"
NOTICE:  2 rows were skipped due to data type incompatibility
 id |     nome      | preco | estoque 
----+---------------+-------+---------
  9 | Pendrive 64GB | 59.90 |      40
(1 row)
```

---

## COPY com arquivo no servidor

Grava no disco do **servidor** (aqui, o `/tmp` do servidor do Postgres), não no seu computador. Exige superusuário ou a role `pg_write_server_files`.

```sql
COPY pedidos TO '/tmp/pedidos.csv' WITH (FORMAT csv, HEADER);

CREATE TEMP TABLE pedidos_import (LIKE pedidos);
COPY pedidos_import FROM '/tmp/pedidos.csv' WITH (FORMAT csv, HEADER);

SELECT count(*) AS importados FROM pedidos_import;
```

Resultado:

```text
 importados 
------------
          5
(1 row)
```

---

## Opções mais usadas

| Opção | Para quê |
|---|---|
| `FORMAT csv` / `text` / `binary` | formato do arquivo (`text` usa tab e é o padrão) |
| `HEADER` | primeira linha com os nomes das colunas |
| `DELIMITER ';'` | separador dos campos |
| `NULL 'NA'` | texto que representa `NULL` |
| `QUOTE '"'` | caractere de aspas do CSV |
| `ENCODING 'LATIN1'` | codificação do arquivo, se não for UTF-8 |
| `FORCE_NULL (coluna)` | trata `""` como `NULL` nessa coluna |
| `ON_ERROR ignore` | pula linhas com tipo inválido (PG17+) |

---

## Desfazer

```sql
ROLLBACK;

SELECT count(*) AS produtos FROM produtos;
```

Resultado:

```text
 produtos 
----------
        6
(1 row)
```
