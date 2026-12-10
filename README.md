# Modelagem Dimensional entre Bancos de Dados (Produção × Homologação)

**Disciplina:** Banco de Dados 2

**Professor:** Wuldson Franco

**Período:** 3º período

**Alunos:** Sandro Joaquim e Danilo Medeiros


## 1. Objetivo

Criar dois bancos de dados PostgreSQL separados:

- **`db_producao`**: banco transacional (OLTP) com as tabelas operacionais.
- **`db_homologacao`**: banco exclusivo para a modelagem dimensional (Star Schema), contendo apenas dimensões e tabela fato.

O banco de homologação é alimentado automaticamente a partir da produção, usando **Views** (extração e transformação) e **Triggers** (carga em tempo real).


## 2. Tecnologias

- PostgreSQL
- Docker
- DBeaver
- Extensão `postgres_fdw` (Foreign Data Wrapper), que permite a comunicação entre os dois bancos

``

## 3. Arquitetura


 db_producao (OLTP)                                    db_homologacao (Star Schema)
┌──────────────────┐                                  ┌──────────────────┐
│ clientes         │──► View ──► Trigger ──► FDW ────►│ dim_cliente      │
│ produtos         │──► View ──► Trigger ──► FDW ────►│ dim_produto      │
│ pedidos          │──► View ──┐                      │ dim_tempo        │
│ itens_pedido     │──► Trigger┴─────────► FDW ──────►│ fato_vendas      │
└──────────────────┘                                  └──────────────────┘
``

### Modelo dimensional (homologação)

| Tabela        | Tipo      | Descrição                                                         |
|---------------|-----------|-------------------------------------------------------------------|
| `dim_cliente` | Dimensão  | Clientes, com chave substituta `sk_cliente`                       |
| `dim_produto` | Dimensão  | Produtos, com chave substituta `sk_produto`                       |
| `dim_tempo`   | Dimensão  | Datas (dia, mês, ano, trimestre), com chave substituta `sk_tempo` |
| `fato_vendas` | Fato      | Quantidade vendida e valor faturado, ligada às três dimensões     |

### Views de extração e transformação (produção)

- `vw_extracao_clientes`: padroniza o nome do cliente em maiúsculas.
- `vw_extracao_produtos`: seleciona os dados do produto para a dimensão.
- `vw_consolidado_vendas`: une pedidos e itens, considerando **apenas pedidos com status `Concluido`**.

### Triggers (produção)

Todas são `AFTER INSERT`:

| Trigger                | Tabela de origem | Efeito na homologação                                      |
|------------------------|------------------|------------------------------------------------------------|
| `trg_sync_dim_cliente` | `clientes`       | Insere o cliente em `dim_cliente` (se ainda não existir)   |
| `trg_sync_dim_produto` | `produtos`       | Insere o produto em `dim_produto` (se ainda não existir)   |
| `trg_sync_fato_vendas` | `itens_pedido`   | Popula `dim_tempo`, resolve as chaves substitutas e grava em `fato_vendas` |

### Detalhe técnico: schemas FDW

O `IMPORT FOREIGN SCHEMA` não traz o `DEFAULT nextval(...)` das colunas `SERIAL`. Por isso, o `postgres_fdw` enviava `NULL` para `sk_*` e o banco rejeitava a inserção. A solução adotada foi usar dois schemas:

- **`fdw_homologacao`**: espelho completo da homologação, usado apenas para **leitura**.
- **`fdw_escrita`**: foreign tables **sem** as colunas `sk_*` e `id_fato`, usadas para **escrita**. Assim, o banco de homologação gera as chaves automaticamente.

---

## 4. Estrutura dos arquivos

| Arquivo                          | Banco onde executa | Função                                                     |
|----------------------------------|--------------------|------------------------------------------------------------|
| `01_criar_bancos.sql`            | `postgres`         | Cria `db_producao` e `db_homologacao`                      |
| `02_homologacao_dimensional.sql` | `db_homologacao`   | **Cria as dimensões e a tabela fato** (arquivo de entrega) |
| `03_producao_views_triggers.sql` | `db_producao`      | Tabelas OLTP, FDW, views e triggers                        |
| `04_testes_simulacao.sql`        | Parte A: `db_producao`, Parte B: `db_homologacao` | Inserts de teste e consulta analítica |



## 5. Como executar (DBeaver)

1. Conecte-se ao banco `postgres` e execute o `01_criar_bancos.sql` **uma linha por vez** (Ctrl+Enter), pois o `CREATE DATABASE` não roda em bloco de transação.
2. Conecte-se ao `db_homologacao` e execute o `02_homologacao_dimensional.sql` (Alt+X).
3. Conecte-se ao `db_producao` e execute o `03_producao_views_triggers.sql` (Alt+X).
   - Ajuste a senha no `CREATE USER MAPPING` se a do seu PostgreSQL for diferente de `1234`.
4. Ainda no `db_producao`, execute os `INSERT`s do `04_testes_simulacao.sql`.
5. Conecte-se ao `db_homologacao` e execute os `SELECT`s do `04_testes_simulacao.sql`.

> Os scripts 02 e 03 foram feitos para bancos vazios. Para repetir o teste, recrie os bancos.


## 6. Resultado esperado

A consulta analítica retorna **3 linhas**:

| Cliente      | Produto       | Quantidade | Valor    |
|--------------|---------------|-----------:|---------:|
| ANA SILVA    | Notebook Pro  | 1          | 4500.00  |
| ANA SILVA    | Mouse Sem Fio | 2          | 240.00   |
| CARLOS SOUZA | Monitor 24pol | 1          | 950.00   |

Conferência de contagens: `clientes = 3`, `produtos = 3`, `datas = 1`, `fatos = 3`.

O pedido da cliente Mariana Lima tem status `Cancelado` e é filtrado pela view, portanto não gera data nem registro na fato.



## 7. Limitações conhecidas

- As triggers atuam apenas em `INSERT`. Atualizações e exclusões na produção não são propagadas.
- O `postgres_fdw` não oferece commit em duas fases, então não há atomicidade distribuída garantida entre os dois bancos.
- Se o banco de homologação estiver indisponível, os inserts na produção falham.
