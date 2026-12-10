-- Dimensão Cliente
CREATE TABLE dim_cliente (
    sk_cliente        SERIAL PRIMARY KEY,
    id_cliente_origem INT UNIQUE NOT NULL,
    nome              VARCHAR(100) NOT NULL,
    cidade            VARCHAR(50),
    estado            CHAR(2)
);

-- Dimensão Produto
CREATE TABLE dim_produto (
    sk_produto        SERIAL PRIMARY KEY,
    id_produto_origem INT UNIQUE NOT NULL,
    nome_produto      VARCHAR(100) NOT NULL,
    categoria         VARCHAR(50)
);

-- Dimensão Tempo
CREATE TABLE dim_tempo (
    sk_tempo      SERIAL PRIMARY KEY,
    data_completa DATE UNIQUE NOT NULL,
    dia           INT NOT NULL,
    mes           INT NOT NULL,
    ano           INT NOT NULL,
    trimestre     INT NOT NULL
);

-- Tabela Fato Vendas (Esquema Estrela / Star Schema)
CREATE TABLE fato_vendas (
    id_fato            SERIAL PRIMARY KEY,
    sk_cliente         INT NOT NULL REFERENCES dim_cliente(sk_cliente),
    sk_produto         INT NOT NULL REFERENCES dim_produto(sk_produto),
    sk_tempo           INT NOT NULL REFERENCES dim_tempo(sk_tempo),
    quantidade_vendida INT NOT NULL,
    valor_faturado     NUMERIC(10, 2) NOT NULL
);