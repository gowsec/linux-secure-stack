-- =============================================================================
-- File       : configs/db/init.sql
-- Phụ trách  : V4 - Đỗ Quỳnh (CSDL & Sao lưu)
-- Mô tả      : Khởi tạo DB 'labdb', bảng 'notes' và role 'labapp' tối thiểu.
-- Lưu ý      : Thay <DB_PASSWORD_HERE> bằng mật khẩu thực tế trong /etc/labapp/labapp.env
-- =============================================================================

CREATE DATABASE labdb;

CREATE ROLE labapp WITH
    LOGIN
    PASSWORD '<DB_PASSWORD_HERE>'
    NOSUPERUSER
    NOCREATEDB
    NOCREATEROLE;

\c labdb

REVOKE CREATE ON SCHEMA public FROM PUBLIC;

CREATE TABLE IF NOT EXISTS notes (
    id SERIAL PRIMARY KEY,
    content TEXT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT now()
);

GRANT CONNECT ON DATABASE labdb TO labapp;
GRANT USAGE ON SCHEMA public TO labapp;
GRANT SELECT, INSERT ON TABLE notes TO labapp;
GRANT USAGE, SELECT ON SEQUENCE notes_id_seq TO labapp;