"""Idempotent initialization for Compose or a local PostgreSQL instance."""

import json
import os
from pathlib import Path
import sys

import psycopg

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from scripts.bootstrap import bootstrap
from scripts.provision_users import provision_users
from pipeline.load import load


def initialize(dsn, profile="demo"):
    with psycopg.connect(dsn) as connection:
        version = connection.execute(
            "SELECT obj_description('public'::regnamespace)"
        ).fetchone()[0]
        existing = connection.execute(
            "SELECT count(*) FROM pg_tables WHERE schemaname='public'"
        ).fetchone()[0]
    if version != "bank-course-v3":
        bootstrap(dsn, upgrade=bool(existing))
    with psycopg.connect(dsn, autocommit=True) as connection:
        connection.execute((ROOT / "sql/11_reject_reason.sql").read_text())
    folder = ROOT / "data" / profile
    expected = json.loads((folder / "manifest.json").read_text())
    with psycopg.connect(dsn) as connection:
        count = connection.execute(
            "SELECT count(*) FROM person WHERE passport LIKE 'SYN%'"
        ).fetchone()[0]
        loans = connection.execute("""SELECT count(*) FROM loan l JOIN client c USING(client_id)
            JOIN person p USING(person_id) WHERE p.passport LIKE 'SYN%'""").fetchone()[
            0
        ]
    if count == 0:
        load(folder, dsn)
    elif count != expected["clients"] or loans < expected["loans"]:
        raise RuntimeError(
            "Данные частично загружены либо не соответствуют профилю. Используйте новую базу или восстановите резервную копию."
        )
    provision_users(dsn, os.environ["DEMO_PASSWORD"])
    print("База готова. Повторный запуск сохраняет данные и пароли.")


if __name__ == "__main__":
    initialize(os.environ["ADMIN_DATABASE_URL"], os.getenv("BANK_PROFILE", "demo"))
