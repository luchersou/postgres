# 09 — Advisory locks e transações em procedures

Dois recursos para controlar transações de dentro do banco:

- **advisory locks**: travas com um número qualquer, que a aplicação decide o que significa;
- **procedures**: podem dar `COMMIT` no meio do código, o que funções não podem.

**Como rodar:** as primeiras seções usam **dois terminais** (`-- Sessão A` e `-- Sessão B`); as de procedure, só a sessão A. No fim, os dados voltam a ser os do `dados.json`.

---

## Advisory lock: só um processo fecha o pedido 4

Fechar um pedido envolve chamar o banco, o gateway de pagamento e o e-mail. Nenhuma linha específica representa "estar fechando o pedido 4", então a trava é um número: `(1, 4)`, onde `1` é o código da operação "fechar pedido" e `4` é o pedido.

```sql
-- Sessão A
BEGIN;
SELECT pg_advisory_xact_lock(1, 4);    -- espera, se outro já tiver a trava
SELECT 'fechando o pedido 4' AS sessao_a;
```

Resultado:

```text
 pg_advisory_xact_lock 
-----------------------
 
(1 row)

      sessao_a       
---------------------
 fechando o pedido 4
(1 row)
```

A sessão B tenta pegar a mesma trava sem esperar:

```sql
-- Sessão B
SELECT pg_try_advisory_xact_lock(1, 4) AS pedido_4,
       pg_try_advisory_xact_lock(1, 2) AS pedido_2;
```

Resultado:

```text
 pedido_4 | pedido_2 
----------+----------
 f        | t
(1 row)
```

O pedido 4 está ocupado (`f`); o pedido 2, livre (`t`). A versão `_xact_` solta a trava sozinha no fim da transação:

```sql
-- Sessão A
COMMIT;
```

```sql
-- Sessão B
SELECT pg_try_advisory_xact_lock(1, 4) AS pedido_4;
```

Resultado:

```text
 pedido_4 
----------
 t
(1 row)
```

---

## Advisory lock de sessão

Sem `_xact_`, a trava dura até `pg_advisory_unlock` ou o fim da conexão, mesmo depois de `COMMIT` e `ROLLBACK`. Útil para garantir que uma rotina (por exemplo, o fechamento do mês) só roda em uma conexão por vez.

```sql
-- Sessão A
SELECT pg_advisory_lock(hashtext('fechamento_mensal'));

SELECT locktype, objid, mode, granted
FROM pg_locks
WHERE locktype = 'advisory' AND pid = pg_backend_pid();
```

Resultado:

```text
 pg_advisory_lock 
------------------
 
(1 row)

 locktype |   objid    |     mode      | granted 
----------+------------+---------------+---------
 advisory | 1510307254 | ExclusiveLock | t
(1 row)
```

```sql
-- Sessão B
SELECT pg_try_advisory_lock(hashtext('fechamento_mensal')) AS posso_rodar;
```

Resultado:

```text
 posso_rodar 
-------------
 f
(1 row)
```

```sql
-- Sessão A
SELECT pg_advisory_unlock(hashtext('fechamento_mensal')) AS soltou;
```

Resultado:

```text
 soltou 
--------
 t
(1 row)
```

`hashtext` transforma um nome num número, para não precisar decorar códigos.

| Função | Espera? | Solta quando |
|---|---|---|
| `pg_advisory_xact_lock(k)` | sim | fim da transação |
| `pg_try_advisory_xact_lock(k)` | não, retorna `f` | fim da transação |
| `pg_advisory_lock(k)` | sim | `pg_advisory_unlock(k)` ou fim da conexão |
| `pg_try_advisory_lock(k)` | não, retorna `f` | `pg_advisory_unlock(k)` ou fim da conexão |
| `..._shared` | — | versões compartilhadas (várias sessões juntas) |

---

## Procedure com COMMIT no meio

Reajustar preços em lotes: cada produto é gravado com `COMMIT` separado. Se o processo cair no meio, o que já foi feito fica, e os locks são soltos a cada passo.

```sql
-- Sessão A
CREATE PROCEDURE reajustar_precos(percentual numeric)
LANGUAGE plpgsql
AS $$
DECLARE
    p record;
BEGIN
    FOR p IN SELECT id, nome FROM produtos WHERE ativo ORDER BY id LOOP
        UPDATE produtos
        SET preco = round(preco * (1 + percentual / 100), 2)
        WHERE id = p.id;

        COMMIT;    -- grava este produto e abre uma transação nova

        RAISE NOTICE 'produto % (%) reajustado', p.id, p.nome;
    END LOOP;
END;
$$;

CALL reajustar_precos(10);

SELECT id, nome, preco FROM produtos ORDER BY id;
```

Resultado:

```text
NOTICE:  produto 1 (Notebook) reajustado
NOTICE:  produto 2 (Mouse) reajustado
NOTICE:  produto 3 (Teclado) reajustado
NOTICE:  produto 4 (Monitor) reajustado
NOTICE:  produto 5 (SQL na Prática) reajustado
 id |      nome      |  preco  
----+----------------+---------
  1 | Notebook       | 4950.00
  2 | Mouse          |  132.00
  3 | Teclado        |  275.00
  4 | Monitor        | 1320.00
  5 | SQL na Prática |   99.00
  6 | Fone de Ouvido |  300.00
(6 rows)
```

O Fone de Ouvido (inativo) ficou de fora.

---

## Onde COMMIT não é permitido

Dentro de uma transação aberta com `BEGIN`, a procedure não pode encerrar a transação de quem a chamou:

```sql
-- Sessão A
BEGIN;
CALL reajustar_precos(10);
ROLLBACK;
```

Resultado:

```text
ERROR:  invalid transaction termination
CONTEXT:  PL/pgSQL function reajustar_precos(numeric) line 10 at COMMIT
```

Funções nunca podem usar `COMMIT`, porque rodam dentro do comando que as chamou:

```sql
-- Sessão A
CREATE FUNCTION tentar_commit() RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
    COMMIT;
END;
$$;

SELECT tentar_commit();
```

Resultado:

```text
ERROR:  invalid transaction termination
CONTEXT:  PL/pgSQL function tentar_commit() line 3 at COMMIT
```

Um bloco `DO` também pode usar `COMMIT` e `ROLLBACK`, quando rodado fora de transação:

```sql
-- Sessão A
DO $$
BEGIN
    UPDATE produtos SET preco = round(preco / 1.10, 2) WHERE ativo;   -- desfaz o reajuste
    COMMIT;

    UPDATE produtos SET preco = 0;    -- descartado logo abaixo
    ROLLBACK;
END;
$$;

SELECT id, nome, preco FROM produtos ORDER BY id;
```

Resultado:

```text
 id |      nome      |  preco  
----+----------------+---------
  1 | Notebook       | 4500.00
  2 | Mouse          |  120.00
  3 | Teclado        |  250.00
  4 | Monitor        | 1200.00
  5 | SQL na Prática |   90.00
  6 | Fone de Ouvido |  300.00
(6 rows)
```

Os preços voltaram aos do `dados.json`, e o `UPDATE ... SET preco = 0` foi descartado.

| Onde | `COMMIT` / `ROLLBACK` |
|---|---|
| `PROCEDURE` chamada com `CALL` fora de transação | sim |
| `DO` fora de transação | sim |
| `PROCEDURE` chamada dentro de `BEGIN ... ` | não |
| `FUNCTION` | nunca |

---

## Limpar

```sql
-- Sessão A
DROP PROCEDURE reajustar_precos(numeric);
DROP FUNCTION tentar_commit();
```
