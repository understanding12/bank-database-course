import argparse
import os
from pathlib import Path

import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = "sql/01_schema.sql"
SEED = "sql/07_seed.sql"
MIGRATION = "migrations/normalize.sql"
SINGLE_BORROWER = "migrations/single_borrower.sql"
MODULES = (
    "sql/04_reports.sql",
    "sql/02_operations.sql",
    "sql/03_triggers.sql",
    "sql/05_indexes.sql",
    "sql/06_access.sql",
)


def schema_version(connection):
    return connection.execute(
        """SELECT CASE
               WHEN to_regclass('public.person') IS NULL THEN
                    CASE WHEN NOT EXISTS (SELECT FROM pg_tables WHERE schemaname='public')
                         THEN 'empty' ELSE 'unknown' END
               WHEN to_regclass('public.v_contract') IS NOT NULL
                    AND to_regclass('public.v_application') IS NOT NULL
                    AND to_regclass('public.v_person') IS NOT NULL
                    AND EXISTS (SELECT FROM information_schema.columns
                                WHERE table_schema='public' AND table_name='person'
                                AND column_name='last_name') THEN
                    CASE WHEN to_regclass('public.loan_borrower') IS NULL
                         THEN 'current' ELSE 'normalized' END
               ELSE coalesce(obj_description('public'::regnamespace),'unknown')
           END"""
    ).fetchone()[0]


def bootstrap(dsn, upgrade=False):
    with psycopg.connect(dsn) as connection:
        connection.execute("SET LOCAL TIME ZONE 'Europe/Moscow'")
        connection.execute("SET LOCAL search_path = public, pg_temp")
        connection.execute(
            "SELECT pg_advisory_xact_lock(hashtext('bank-course-bootstrap'))"
        )
        version = schema_version(connection)
        if version == "current" and upgrade:
            return []
        if version == "empty":
            files = [SCHEMA, SEED, *MODULES]
        elif version == "bank-course-v4" and upgrade:
            files = [MIGRATION, SINGLE_BORROWER, *MODULES]
        elif version == "normalized" and upgrade:
            files = [SINGLE_BORROWER]
        else:
            raise RuntimeError(
                "Нужна пустая база или резервная копия предыдущей схемы с --upgrade."
            )
        name = connection.execute("SELECT current_database()").fetchone()[0]
        connection.execute(
            sql.SQL("ALTER DATABASE {} SET timezone TO 'Europe/Moscow'").format(
                sql.Identifier(name)
            )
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
            connection.execute((ROOT / filename).read_text())
        connection.execute("REFRESH MATERIALIZED VIEW mv_monthly_cashflow")
    return files


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--dsn", default=os.getenv("ADMIN_DATABASE_URL"))
    parser.add_argument("--upgrade", action="store_true")
    args = parser.parse_args()
    if not args.dsn:
        parser.error("Укажите ADMIN_DATABASE_URL или --dsn")
    bootstrap(args.dsn, args.upgrade)
