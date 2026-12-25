import argparse
import csv
from datetime import date
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from scripts.bootstrap import bootstrap, schema_version
from pipeline.load import load
from pipeline.validate import validate


def snapshot(connection):
    keys = [
        ("client", "client_id"),
        ("loan", "loan_id"),
        ("payment", "operation_id"),
        ("account", "account_id"),
    ]
    migrated = connection.execute(
        "SELECT to_regclass('v_contract') IS NOT NULL"
    ).fetchone()[0]
    result = {}
    for table, key in keys:
        relation = "v_contract" if table == "loan" and migrated else table
        fields = "to_jsonb(t)-'payment_id'" if table == "payment" else "to_jsonb(t)"
        query = sql.SQL(
            "SELECT count(*),md5(coalesce(string_agg(({})::text,'' ORDER BY {}),'')) FROM {} t"
        ).format(sql.SQL(fields), sql.Identifier(key), sql.Identifier(relation))
        result[table] = connection.execute(query).fetchone()
    return result


def check(dsn):
    with psycopg.connect(dsn) as connection:
        if schema_version(connection) == 'empty':
            raise RuntimeError("Укажите отдельную копию заполненной базы перед нормализацией")
        if schema_version(connection) == 'current':
            raise RuntimeError("Эта база уже обновлена")
        before = snapshot(connection)
    files = bootstrap(dsn, upgrade=True)
    assert bootstrap(dsn, upgrade=True) == []
    with psycopg.connect(dsn) as connection:
        assert schema_version(connection) == 'current'
        after = snapshot(connection)
        assert before == after
        assert connection.execute(
            "SELECT to_regclass('app_user'),to_regclass('app_session')"
        ).fetchone() == ("app_user", "app_session")
        validated = validate(connection, date(2026, 11, 15))
        assert validated["passed"]
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp) / "demo"
        shutil.copytree(ROOT / "data/demo", folder)
        path = folder / "clients.csv"
        with path.open() as stream:
            rows = list(csv.DictReader(stream))
        rows[0]["birth_date"] = "2024-01-01"
        with path.open("w", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=rows[0])
            writer.writeheader()
            writer.writerows(rows)
        manifest = json.loads((folder / "manifest.json").read_text())
        manifest["files"]["clients.csv"] = hashlib.sha256(path.read_bytes()).hexdigest()
        (folder / "manifest.json").write_text(json.dumps(manifest))
        try:
            load(folder, dsn)
        except ValueError as exc:
            assert "отклонён" in str(exc)
        else:
            raise AssertionError("Некорректная запись принята")
        rejects = json.loads((folder / "rejects.json").read_text())
        assert len(rejects) == 1
    with psycopg.connect(dsn) as connection:
        assert snapshot(connection) == after
    return {
        "date": str(date.today()),
        "migration_to_current": {
            "files": files,
            "preserved_tables": list(before),
            "counts": {k: v[0] for k, v in before.items()},
            "row_contents_checksum_verified": True,
            "invariants": validated["violations"],
        },
        "invalid_import": {"rejected_rows": rejects, "original_rows_preserved": True},
        "passed": True,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--dsn", default=os.getenv("ADMIN_DATABASE_URL"))
    args = parser.parse_args()
    if not args.dsn:
        parser.error("Укажите новую контрольную БД через ADMIN_DATABASE_URL")
    result = check(args.dsn)
    (ROOT / "reports/migration-import.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2)
    )
    print(json.dumps(result, ensure_ascii=False, indent=2))
