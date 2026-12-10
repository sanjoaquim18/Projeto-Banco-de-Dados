CREATE TABLE clientes (
    id_cliente SERIAL PRIMARY KEY,
    nome       VARCHAR(100) NOT NULL,
    cidade     VARCHAR(50),
    estado     CHAR(2)
);

CREATE TABLE produtos (
    id_produto     SERIAL PRIMARY KEY,
    nome_produto   VARCHAR(100) NOT NULL,
    categoria      VARCHAR(50),
    preco_unitario NUMERIC(10, 2) NOT NULL
);

CREATE TABLE pedidos (
    id_pedido   SERIAL PRIMARY KEY,
    id_cliente  INT REFERENCES clientes(id_cliente),
    data_pedido DATE NOT NULL,
    status      VARCHAR(20) DEFAULT 'Concluido'
);

CREATE TABLE itens_pedido (
    id_item     SERIAL PRIMARY KEY,
    id_pedido   INT REFERENCES pedidos(id_pedido),
    id_produto  INT REFERENCES produtos(id_produto),
    quantidade  INT NOT NULL,
    valor_total NUMERIC(10, 2) NOT NULL
);

-- ----------------------------------------------------------------------------
-- 2. INTEGRAÇÃO ENTRE BANCOS (postgres_fdw)
-- ----------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS postgres_fdw;

CREATE SERVER server_homologacao
    FOREIGN DATA WRAPPER postgres_fdw
    OPTIONS (host 'localhost', port '5432', dbname 'db_homologacao');

-- ATENÇÃO: ajuste a senha abaixo se necessário
CREATE USER MAPPING FOR CURRENT_USER
    SERVER server_homologacao
    OPTIONS (user 'postgres', password '1234');

-- 2.1 SCHEMA DE LEITURA: espelho completo da homologação (usado em SELECTs)
CREATE SCHEMA fdw_homologacao;
IMPORT FOREIGN SCHEMA public FROM SERVER server_homologacao INTO fdw_homologacao;

-- 2.2 SCHEMA DE ESCRITA: foreign tables SEM as colunas SERIAL (sk_*, id_fato).
--     Assim o postgres_fdw não envia NULL e o DEFAULT nextval() da homologação
--     gera a chave substituta normalmente.
CREATE SCHEMA fdw_escrita;

CREATE FOREIGN TABLE fdw_escrita.dim_cliente (
    id_cliente_origem INT,
    nome              VARCHAR(100),
    cidade            VARCHAR(50),
    estado            CHAR(2)
) SERVER server_homologacao OPTIONS (schema_name 'public', table_name 'dim_cliente');

CREATE FOREIGN TABLE fdw_escrita.dim_produto (
    id_produto_origem INT,
    nome_produto      VARCHAR(100),
    categoria         VARCHAR(50)
) SERVER server_homologacao OPTIONS (schema_name 'public', table_name 'dim_produto');

CREATE FOREIGN TABLE fdw_escrita.dim_tempo (
    data_completa DATE,
    dia           INT,
    mes           INT,
    ano           INT,
    trimestre     INT
) SERVER server_homologacao OPTIONS (schema_name 'public', table_name 'dim_tempo');

CREATE FOREIGN TABLE fdw_escrita.fato_vendas (
    sk_cliente         INT,
    sk_produto         INT,
    sk_tempo           INT,
    quantidade_vendida INT,
    valor_faturado     NUMERIC(10, 2)
) SERVER server_homologacao OPTIONS (schema_name 'public', table_name 'fato_vendas');

-- ----------------------------------------------------------------------------
-- 3. VIEWS DE EXTRAÇÃO E TRANSFORMAÇÃO
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_extracao_clientes AS
SELECT
    id_cliente,
    UPPER(nome) AS nome_padronizado,
    cidade,
    estado
FROM clientes;

CREATE OR REPLACE VIEW vw_extracao_produtos AS
SELECT
    id_produto,
    nome_produto,
    categoria
FROM produtos;

CREATE OR REPLACE VIEW vw_consolidado_vendas AS
SELECT
    p.id_pedido,
    p.id_cliente,
    ip.id_produto,
    p.data_pedido,
    ip.quantidade,
    ip.valor_total
FROM pedidos p
INNER JOIN itens_pedido ip ON p.id_pedido = ip.id_pedido
WHERE p.status = 'Concluido';

-- ----------------------------------------------------------------------------
-- 4. TRIGGER FUNCTIONS & TRIGGERS (CARGA AUTOMÁTICA)
-- ----------------------------------------------------------------------------

-- Dimensão Cliente
CREATE OR REPLACE FUNCTION fn_sync_dim_cliente()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO fdw_escrita.dim_cliente (id_cliente_origem, nome, cidade, estado)
    SELECT v.id_cliente, v.nome_padronizado, v.cidade, v.estado
    FROM vw_extracao_clientes v
    WHERE v.id_cliente = NEW.id_cliente
      AND NOT EXISTS (
          SELECT 1 FROM fdw_homologacao.dim_cliente d
          WHERE d.id_cliente_origem = v.id_cliente
      );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_sync_dim_cliente
AFTER INSERT ON clientes
FOR EACH ROW EXECUTE FUNCTION fn_sync_dim_cliente();

-- Dimensão Produto
CREATE OR REPLACE FUNCTION fn_sync_dim_produto()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO fdw_escrita.dim_produto (id_produto_origem, nome_produto, categoria)
    SELECT v.id_produto, v.nome_produto, v.categoria
    FROM vw_extracao_produtos v
    WHERE v.id_produto = NEW.id_produto
      AND NOT EXISTS (
          SELECT 1 FROM fdw_homologacao.dim_produto d
          WHERE d.id_produto_origem = v.id_produto
      );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_sync_dim_produto
AFTER INSERT ON produtos
FOR EACH ROW EXECUTE FUNCTION fn_sync_dim_produto();

-- Dimensão Tempo + Fato Vendas
CREATE OR REPLACE FUNCTION fn_sync_fato_vendas()
RETURNS TRIGGER AS $$
DECLARE
    v_data       DATE;
    v_id_cliente INT;
    v_sk_cliente INT;
    v_sk_produto INT;
    v_sk_tempo   INT;
BEGIN
    -- A View só devolve pedidos com status 'Concluido'
    SELECT v.data_pedido, v.id_cliente
      INTO v_data, v_id_cliente
    FROM vw_consolidado_vendas v
    WHERE v.id_pedido = NEW.id_pedido
      AND v.id_produto = NEW.id_produto
    LIMIT 1;

    IF v_data IS NOT NULL THEN
        -- Popula dim_tempo se a data ainda não existir
        INSERT INTO fdw_escrita.dim_tempo (data_completa, dia, mes, ano, trimestre)
        SELECT
            v_data,
            EXTRACT(DAY     FROM v_data)::INT,
            EXTRACT(MONTH   FROM v_data)::INT,
            EXTRACT(YEAR    FROM v_data)::INT,
            EXTRACT(QUARTER FROM v_data)::INT
        WHERE NOT EXISTS (
            SELECT 1 FROM fdw_homologacao.dim_tempo t
            WHERE t.data_completa = v_data
        );

        -- Recupera as Surrogate Keys geradas na homologação
        SELECT sk_cliente INTO v_sk_cliente FROM fdw_homologacao.dim_cliente WHERE id_cliente_origem = v_id_cliente;
        SELECT sk_produto INTO v_sk_produto FROM fdw_homologacao.dim_produto WHERE id_produto_origem = NEW.id_produto;
        SELECT sk_tempo   INTO v_sk_tempo   FROM fdw_homologacao.dim_tempo    WHERE data_completa    = v_data;

        IF v_sk_cliente IS NULL OR v_sk_produto IS NULL OR v_sk_tempo IS NULL THEN
            RAISE EXCEPTION 'Dimensão não encontrada (cliente=%, produto=%, tempo=%)',
                v_sk_cliente, v_sk_produto, v_sk_tempo;
        END IF;

        INSERT INTO fdw_escrita.fato_vendas
            (sk_cliente, sk_produto, sk_tempo, quantidade_vendida, valor_faturado)
        VALUES
            (v_sk_cliente, v_sk_produto, v_sk_tempo, NEW.quantidade, NEW.valor_total);
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_sync_fato_vendas
AFTER INSERT ON itens_pedido
FOR EACH ROW EXECUTE FUNCTION fn_sync_fato_vendas();