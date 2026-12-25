"""Три реальных запроса; одинаковая БД до/после трёх выбранных индексов."""

import argparse
from datetime import date
import json
import os
from pathlib import Path
import platform
from statistics import median
import psycopg

ROOT = Path(__file__).resolve().parents[1]
INDEXES = ["idx_ledger_account_recent", "idx_schedule_due", "idx_loan_client_date"]


def benchmark(dsn, out):
    with psycopg.connect(dsn, autocommit=True) as c:
        account = c.execute(
            "SELECT account_id FROM account WHERE account_type='client' ORDER BY account_id DESC LIMIT 1"
        ).fetchone()[0]
        client = c.execute(
            "SELECT client_id FROM account WHERE account_id=%s", (account,)
        ).fetchone()[0]
        queries = [
            (
                "account_history",
                "SELECT entry_id,operation_id,amount_delta FROM ledger_entry WHERE account_id=%s ORDER BY entry_id DESC LIMIT 50",
                (account,),
            ),
            (
                "monthly_schedule",
                "SELECT loan_id,count(*),sum(amount_due) FROM payment_schedule WHERE due_date>=%s AND due_date<%s GROUP BY loan_id",
                (date(2026, 11, 1), date(2026, 12, 1)),
            ),
            (
                "client_contracts",
                "SELECT loan_id,issue_date,amount,status FROM loan WHERE client_id=%s ORDER BY issue_date DESC,loan_id DESC LIMIT 20",
                (client,),
            ),
        ]
        for name in INDEXES:
            c.execute("DROP INDEX IF EXISTS " + name)
        c.execute("ANALYZE")
        results = {
            name: {"sql": q, "parameters": list(map(str, args))}
            for name, q, args in queries
        }
        for phase in ["before", "after"]:
            if phase == "after":
                c.execute((ROOT / "sql/09_indexes.sql").read_text())
                c.execute("ANALYZE")
            for name, q, args in queries:
                c.execute(
                    q, args
                ).fetchall()  # одинаковый прогрев, не сравниваем холодный кэш с тёплым
                runs = [
                    c.execute(
                        "EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + q, args
                    ).fetchone()[0][0]
                    for _ in range(5)
                ]
                timings = [r["Execution Time"] for r in runs]
                results[name][phase] = {
                    "median_execution_ms": median(timings),
                    "execution_ms": timings,
                    "planning_ms": [r["Planning Time"] for r in runs],
                    "plan": runs[-1],
                }

        # Стоимость индексов: 1000 строк графика в откатываемой транзакции.
        # Данные и триггеры неизменны; тест не входит в бизнес-набор.
        def write_probe():
            times = []
            for _ in range(5):
                c.execute("BEGIN")
                r = c.execute(
                    "EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) UPDATE payment_schedule SET due_date=due_date+1 WHERE schedule_id IN (SELECT schedule_id FROM payment_schedule ORDER BY schedule_id LIMIT 1000)"
                ).fetchone()[0][0]
                times.append(r["Execution Time"])
                c.execute("ROLLBACK")
            return median(times)

        after_write = write_probe()
        for name in INDEXES:
            c.execute("DROP INDEX IF EXISTS " + name)
        before_write = write_probe()
        c.execute((ROOT / "sql/09_indexes.sql").read_text())
        c.execute("ANALYZE")
        counts = dict(
            c.execute(
                "SELECT relname,n_live_tup FROM pg_stat_user_tables WHERE schemaname='public'"
            )
        )
        result = {
            "engine": c.execute("SELECT version()").fetchone()[0],
            "host": platform.machine(),
            "repetitions": 5,
            "cache": "one warmup per query and phase",
            "planner_forced": False,
            "queries": results,
            "statistics_estimates": counts,
            "index_write_cost": {
                "operation": "UPDATE 1000 due_date values; each run rolled back",
                "before_median_ms": before_write,
                "after_median_ms": after_write,
            },
            "limitations": "Single local host and warm cache; no claim about 100 simultaneous users or production latency.",
        }
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(result, ensure_ascii=False, indent=2))
    for name, r in results.items():
        print(
            name,
            r["before"]["median_execution_ms"],
            "->",
            r["after"]["median_execution_ms"],
            "ms",
        )
    return result


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--dsn", default=os.getenv("ADMIN_DATABASE_URL"))
    p.add_argument("--output", type=Path, default=ROOT / "reports/benchmark.json")
    a = p.parse_args()
    if not a.dsn:
        p.error("Нужно подключение к отдельной performance-БД")
    benchmark(a.dsn, a.output)
