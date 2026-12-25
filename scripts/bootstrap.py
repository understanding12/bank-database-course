"""Initialize an empty database or upgrade an existing copy without dropping rows."""

import argparse
import os
from pathlib import Path

import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[1]
INITIAL = ["01_schema_lab.sql", "02_data_lab.sql", "03_migration.sql", "04_logic.sql"]
EXTENSION = [
    "05_extension.sql",
    "06_reports.sql",
    "07_api_functions.sql",
    "08_privileges.sql",
]
AUTH = ["10_auth.sql"]
RULES = ["11_reject_reason.sql"]


NORMALIZATION = ["12_normalization.sql"]


def bootstrap(dsn, upgrade=False):
    with psycopg.connect(dsn, autocommit=True) as connection:
        connection.execute("SET TIME ZONE 'Europe/Moscow'")
        name = connection.execute("SELECT current_database()").fetchone()[0]
        connection.execute(
            sql.SQL("ALTER DATABASE {} SET timezone TO 'Europe/Moscow'").format(
                sql.Identifier(name)
            )
        )
        existing = connection.execute(
            "SELECT count(*) FROM pg_tables WHERE schemaname='public'"
        ).fetchone()[0]
        version = connection.execute(
            "SELECT obj_description('public'::regnamespace)"
        ).fetchone()[0]
        if existing and not upgrade:
            raise RuntimeError(
                "База не пуста. Используйте --upgrade только для резервной копии известной схемы."
            )
        if not existing:
            files = INITIAL + EXTENSION + AUTH + RULES + NORMALIZATION
        elif version == "bank-course-v2":
            files = AUTH + RULES + NORMALIZATION
        elif version == "bank-course-v3":
            files = RULES + NORMALIZATION
        elif version == "bank-course-v4":
            files = NORMALIZATION
        elif version == "bank-course-v5":
            files = []
        elif connection.execute(
            "SELECT to_regclass('loan_balance'),to_regclass('loan_application')"
        ).fetchone() == ("loan_balance", None):
            files = EXTENSION + AUTH + RULES + NORMALIZATION
        else:
            raise RuntimeError(
                "Неизвестная или частично установленная схема. Проверьте копию перед миграцией."
            )
        if not connection.execute(
            "SELECT 1 FROM pg_roles WHERE rolname='bank_app'"
        ).fetchone():
            connection.execute(
                "CREATE ROLE bank_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT"
            )
        password = os.getenv("APP_DB_PASSWORD")
        if password:
            connection.execute(
                sql.SQL("ALTER ROLE bank_app PASSWORD {}").format(sql.Literal(password))
            )
        for filename in files:
            connection.execute((ROOT / "sql" / filename).read_text())
            print("Applied", filename)
        connection.execute((ROOT / "sql/09_indexes.sql").read_text())
        return files


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--dsn", default=os.getenv("ADMIN_DATABASE_URL"))
    parser.add_argument("--upgrade", action="store_true")
    args = parser.parse_args()
    if not args.dsn:
        parser.error("Укажите ADMIN_DATABASE_URL или --dsn")
    bootstrap(args.dsn, args.upgrade)
