"""Эксперимент без защиты и реальная операция в двух независимых соединениях."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import secrets
from threading import Barrier
import psycopg

ROOT = Path(__file__).resolve().parents[1]


def experiment(dsn, out):
    uid = secrets.token_hex(4)
    lab = "concurrency_" + uid
    with psycopg.connect(dsn, autocommit=True) as c:
        c.execute("CREATE SCHEMA " + lab)
        c.execute(
            "CREATE TABLE "
            + lab
            + ".unsafe_balance(id INT PRIMARY KEY,balance NUMERIC)"
        )
        c.execute("INSERT INTO " + lab + ".unsafe_balance VALUES(1,100)")
        accounts = []
        for i in range(3):
            id = c.execute(
                "SELECT create_client('Тест',%s,NULL,%s,NULL,'1980-01-01','2020-01-01')",
                ("Конкурентный Тест", uid + str(i)),
            ).fetchone()[0]
            acc = c.execute(
                "SELECT open_account(%s,%s,'2020-01-01')", (id, "CONC" + uid + str(i))
            ).fetchone()[0]
            accounts.append(acc)
        c.execute("SELECT deposit(%s,100,'2026-11-15')", (accounts[0],))
    try:
        barrier = Barrier(2)

        def unsafe(_):
            with psycopg.connect(dsn) as c:
                pid = c.execute("SELECT pg_backend_pid()").fetchone()[0]
                before = c.execute(
                    "SELECT balance FROM " + lab + ".unsafe_balance WHERE id=1"
                ).fetchone()[0]
                barrier.wait(timeout=10)
                c.execute(
                    "UPDATE " + lab + ".unsafe_balance SET balance=%s WHERE id=1",
                    (before - 80,),
                )
                return {
                    "backend_pid": pid,
                    "read_balance": str(before),
                    "reported_debit": "80",
                }

        with ThreadPoolExecutor(max_workers=2) as pool:
            bad = list(pool.map(unsafe, range(2)))
        with psycopg.connect(dsn) as c:
            bad_final = c.execute(
                "SELECT balance FROM " + lab + ".unsafe_balance"
            ).fetchone()[0]
        barrier = Barrier(2)

        def protected(target):
            with psycopg.connect(dsn, autocommit=True) as c:
                pid = c.execute("SELECT pg_backend_pid()").fetchone()[0]
                barrier.wait(timeout=10)
                try:
                    with c.transaction():
                        c.execute(
                            "SELECT transfer(%s,%s,80,'2026-11-15')",
                            (accounts[0], target),
                        )
                    return {"backend_pid": pid, "committed": True, "sqlstate": None}
                except psycopg.Error as e:
                    return {
                        "backend_pid": pid,
                        "committed": False,
                        "sqlstate": e.sqlstate,
                        "handling": "transaction rolled back; API maps business conflict to HTTP 409",
                    }

        with ThreadPoolExecutor(max_workers=2) as pool:
            good = list(pool.map(protected, accounts[1:]))
        with psycopg.connect(dsn) as c:
            balances = c.execute(
                "SELECT account_id,balance FROM account WHERE account_id=ANY(%s) ORDER BY account_id",
                (accounts,),
            ).fetchall()
            unbalanced = c.execute(
                "SELECT count(*) FROM (SELECT operation_id FROM ledger_entry GROUP BY operation_id HAVING sum(amount_delta)<>0) x"
            ).fetchone()[0]
        assert (
            bad_final == 20
            and sum(r["committed"] for r in good) == 1
            and balances[0][1] == 20
            and unbalanced == 0
        )
        assert sorted(b[1] for b in balances[1:]) == [0, 80]
        result = {
            "isolation": "READ COMMITTED",
            "unsafe_demo": {
                "separate_lab_table": True,
                "connections": bad,
                "final_balance": str(bad_final),
                "correct_balance_if_both_debits_committed": "-60",
                "anomaly": "lost update: two acknowledgements, only one debit represented",
            },
            "protected_bank_operation": {
                "connections": good,
                "balances": [(id, str(b)) for id, b in balances],
                "committed": sum(r["committed"] for r in good),
                "unbalanced_operations": unbalanced,
                "mechanism": "account rows locked in account_id order; CHECK rejects negative client balance; atomic rollback",
            },
            "passed": True,
        }
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(result, ensure_ascii=False, indent=2))
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return result
    finally:
        with psycopg.connect(dsn, autocommit=True) as c:
            c.execute("DROP SCHEMA " + lab + " CASCADE")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--dsn", default=os.getenv("ADMIN_DATABASE_URL"))
    p.add_argument("--output", type=Path, default=ROOT / "reports/concurrency.json")
    a = p.parse_args()
    if not a.dsn:
        p.error("Нужна отдельная учебная БД")
    experiment(a.dsn, a.output)
