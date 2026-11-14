"""labapp - small Flask app: GET/POST /notes, GET /health.

DB backend is chosen by environment:
  - DB_HOST set   -> PostgreSQL (labdb, role labapp)   [final]
  - DB_HOST unset -> SQLite file at SQLITE_PATH         [temporary]
Secrets come from the environment (EnvironmentFile), never from this code.
"""
import os
import sqlite3

from flask import Flask, g, jsonify, request

app = Flask(__name__)

USE_PG = bool(os.environ.get("DB_HOST"))
PH = "%s" if USE_PG else "?"  # query placeholder differs per driver
SQLITE_PATH = os.environ.get("SQLITE_PATH", "/opt/labapp/dev.db")
MAX_LEN = 1000


def get_conn():
    if "conn" not in g:
        if USE_PG:
            import psycopg2

            g.conn = psycopg2.connect(
                host=os.environ["DB_HOST"],
                port=os.environ.get("DB_PORT", "5432"),
                dbname=os.environ["DB_NAME"],
                user=os.environ["DB_USER"],
                password=os.environ["DB_PASSWORD"],
                connect_timeout=3,
            )
        else:
            g.conn = sqlite3.connect(SQLITE_PATH)
            g.conn.execute(
                "CREATE TABLE IF NOT EXISTS notes ("
                "id INTEGER PRIMARY KEY AUTOINCREMENT, "
                "content TEXT NOT NULL, "
                "created_at TEXT DEFAULT CURRENT_TIMESTAMP)"
            )
    return g.conn


@app.teardown_appcontext
def close_conn(_exc):
    conn = g.pop("conn", None)
    if conn is not None:
        conn.close()


@app.get("/health")
def health():
    try:
        cur = get_conn().cursor()
        cur.execute("SELECT 1")
        cur.fetchone()
        return jsonify(status="ok", db="postgres" if USE_PG else "sqlite")
    except Exception:
        app.logger.exception("health check failed")
        return jsonify(status="error"), 503


@app.get("/notes")
def list_notes():
    try:
        cur = get_conn().cursor()
        cur.execute(
            "SELECT id, content, created_at FROM notes ORDER BY id DESC LIMIT 100"
        )
        rows = [
            {"id": r[0], "content": r[1], "created_at": str(r[2])}
            for r in cur.fetchall()
        ]
        return jsonify(rows)
    except Exception:
        app.logger.exception("GET /notes failed")
        return jsonify(error="internal error"), 500


@app.post("/notes")
def create_note():
    data = request.get_json(silent=True) or {}
    content = data.get("content")
    if not isinstance(content, str) or not content.strip():
        return jsonify(error="'content' must be a non-empty string"), 400
    if len(content) > MAX_LEN:
        return jsonify(error=f"'content' longer than {MAX_LEN} chars"), 400
    try:
        conn = get_conn()
        cur = conn.cursor()
        if USE_PG:
            cur.execute(
                f"INSERT INTO notes (content) VALUES ({PH}) RETURNING id",
                (content.strip(),),
            )
            new_id = cur.fetchone()[0]
        else:
            cur.execute(
                f"INSERT INTO notes (content) VALUES ({PH})", (content.strip(),)
            )
            new_id = cur.lastrowid
        conn.commit()
        return jsonify(id=new_id, content=content.strip()), 201
    except Exception:
        app.logger.exception("POST /notes failed")
        return jsonify(error="internal error"), 500