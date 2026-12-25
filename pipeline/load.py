"""Пакетный импорт. CSV проверяются до загрузки; каждая партия атомарна."""

import argparse
import csv
from datetime import date
from decimal import Decimal
import hashlib
import json
import os
import re
from pathlib import Path
import time
import psycopg
from pipeline.validate import validate


def load(folder: Path, dsn, batch_size=50):
    started = time.perf_counter()
    manifest = json.loads((folder / "manifest.json").read_text())
    for name, sha in manifest["files"].items():
        if hashlib.sha256((folder / name).read_bytes()).hexdigest() != sha:
            raise ValueError("Нарушена контрольная сумма " + name)
    as_of = date.fromisoformat(manifest["as_of"])
    rejects = []
    people = []
    seen = set()
    for line, row in enumerate(csv.DictReader((folder / "clients.csv").open()), 2):
        try:
            birth = date.fromisoformat(row["birth_date"])
            registered = date.fromisoformat(row["registered_at"])
            if not row["last_name"].strip() or not row["first_name"].strip() or not row["passport"].strip():
                raise ValueError("Пустое имя или паспорт")
            if row["passport"] in seen:
                raise ValueError("Повтор паспорта в файле")
            if (
                registered.year
                - birth.year
                - ((registered.month, registered.day) < (birth.month, birth.day))
            ) < 18:
                raise ValueError("Клиент младше 18 лет на дату регистрации")
            if not re.fullmatch(r"(?:\+7|8)[0-9]{10}", row["phone"]):
                raise ValueError("Ожидается +7 или 8 и 10 цифр")
            if len(row["passport"]) > 20:
                raise ValueError("Превышена длина поля")
            int(row["external_id"])
            seen.add(row["passport"])
            people.append(row)
        except (ValueError, KeyError) as e:
            rejects.append({"line": line, "entity": "client", "reason": str(e)})
    (folder / "rejects.json").write_text(
        json.dumps(rejects, ensure_ascii=False, indent=2)
    )
    loans = list(csv.DictReader((folder / "loans.csv").open()))
    if rejects:
        raise ValueError("Входной пакет отклонён до загрузки; см. rejects.json")
    mapping = {}
    accounts = {}
    committed_batches = 0
    try:
        with psycopg.connect(dsn, autocommit=True) as c:
            if c.execute("SELECT obj_description('public'::regnamespace)").fetchone()[
                0
            ] not in ("bank-course-v5",):
                raise ValueError("Нужна схема bank-course-v5")
            if c.execute(
                "SELECT 1 FROM person WHERE passport LIKE 'SYN%' LIMIT 1"
            ).fetchone():
                raise ValueError(
                    "Синтетический набор уже загружен; используйте новую БД"
                )
            for start in range(0, len(people), batch_size):
                batch = people[start : start + batch_size]
                with c.transaction():
                    c.execute(
                        "CREATE TEMP TABLE import_client(ext INT,surname TEXT,given_name TEXT,middle_name TEXT,passport TEXT,phone TEXT,birth DATE,registered DATE) ON COMMIT DROP"
                    )
                    with c.cursor().copy("COPY import_client FROM STDIN") as copy:
                        for r in batch:
                            copy.write_row(
                                (
                                    int(r["external_id"]),
                                    r["last_name"],
                                    r["first_name"],
                                    r["middle_name"] or None,
                                    r["passport"],
                                    r["phone"],
                                    r["birth_date"],
                                    r["registered_at"],
                                )
                            )
                    rows = c.execute(
                        "SELECT ext,create_client(surname,given_name,middle_name,passport,phone,birth,registered) FROM import_client ORDER BY ext"
                    ).fetchall()
                    for ext, id in rows:
                        mapping[ext] = id
                        acc = c.execute(
                            "SELECT open_account(%s,%s,%s)",
                            (id, f"SYNACC{id:012d}", date(2020, 1, 1)),
                        ).fetchone()[0]
                        accounts[ext] = acc
                committed_batches += 1
            products = {
                r[1]: r[0]
                for r in c.execute("SELECT product_id,product_type FROM loan_product")
            }
            employees = [
                r[0]
                for r in c.execute(
                    "SELECT employee_id FROM employee ORDER BY employee_id"
                )
            ]
            for start in range(0, len(loans), batch_size):
                batch = loans[start : start + batch_size]
                with c.transaction():
                    for ix, r in enumerate(batch, start):
                        ext = int(r["external_client"])
                        client = mapping[ext]
                        account = accounts[ext]
                        issued = date.fromisoformat(r["issued_on"])
                        amount = Decimal(r["amount"])
                        rate = Decimal(r["rate"])
                        app = c.execute(
                            "SELECT submit_application(%s,%s,%s,%s,%s,%s)",
                            (
                                client,
                                products[r["product_type"]],
                                account,
                                amount,
                                int(r["term_months"]),
                                issued,
                            ),
                        ).fetchone()[0]
                        loan = c.execute(
                            "SELECT decide_application(%s,%s,true,%s,%s)",
                            (app, employees[ix % len(employees)], rate, issued),
                        ).fetchone()[0]
                        if ix % 7 == 0:
                            other = mapping[(ext % len(mapping)) + 1]
                            c.execute(
                                "INSERT INTO loan_borrower VALUES(%s,%s,'guarantor')",
                                (loan, other),
                            )
                        schedule = c.execute(
                            "SELECT schedule_id,due_date,amount_due FROM payment_schedule WHERE loan_id=%s ORDER BY payment_no",
                            (loan,),
                        ).fetchall()
                        # Деньги на выплаты поступают через учётную операцию, баланс не правится напрямую.
                        c.execute("SELECT deposit(%s,%s,%s)", (account, amount, issued))
                        if r["scenario"] == "closed":
                            total = sum(s[2] for s in schedule)
                            c.execute(
                                "SELECT deposit(%s,%s,%s)", (account, total, issued)
                            )
                            c.execute(
                                "CALL repay_early(%s,%s,%s)", (loan, total, issued)
                            )
                        elif r["scenario"] != "overdue":
                            for _, due, planned in schedule[:3]:
                                if due > as_of:
                                    break
                                pay = (
                                    (planned / 2).quantize(Decimal(".01"))
                                    if r["scenario"] == "partial"
                                    else planned
                                )
                                c.execute(
                                    "CALL make_payment(%s,%s,%s)", (loan, pay, due)
                                )
                                if r["scenario"] == "partial":
                                    break
                committed_batches += 1
            with c.transaction():
                c.execute("SELECT mark_overdue_loans(%s)", (as_of,))
                c.execute("SELECT accrue_penalties(%s)", (as_of,))
                # Отдельные ещё не рассмотренные и отклонённые заявки.
                for ext in list(mapping)[:10]:
                    app = c.execute(
                        "SELECT submit_application(%s,%s,%s,50000,6,%s)",
                        (mapping[ext], products["consumer"], accounts[ext], as_of),
                    ).fetchone()[0]
                    if ext % 2 == 0:
                        c.execute(
                            "SELECT decide_application(%s,%s,false,0,%s)",
                            (app, employees[0], as_of),
                        )
                c.execute("SELECT refresh_analytics()")
            result = validate(c, as_of)
    except Exception as e:
        (folder / "load-error.json").write_text(
            json.dumps(
                {
                    "error_type": type(e).__name__,
                    "message": str(e),
                    "committed_batches": committed_batches,
                    "hint": "Исправьте вход и повторите на новой БД; откатившаяся партия не фиксируется.",
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        raise
    result.update(
        profile=manifest["profile"],
        seed=manifest["seed"],
        batches=committed_batches,
        duration_seconds=round(time.perf_counter() - started, 3),
        rejected_rows=len(rejects),
    )
    threshold = {"control": 0, "demo": 1000, "performance": 100000}[manifest["profile"]]
    result["volume_passed"] = result["operational_rows"] >= threshold
    (folder / "load-report.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2)
    )
    if not result["passed"] or not result["volume_passed"]:
        raise RuntimeError("Проверка загруженного набора не пройдена")
    (folder / "load-error.json").unlink(missing_ok=True)
    return result


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("folder", type=Path)
    p.add_argument("--dsn", default=os.getenv("ADMIN_DATABASE_URL"))
    p.add_argument("--batch-size", type=int, default=50)
    a = p.parse_args()
    if not a.dsn:
        p.error("Укажите ADMIN_DATABASE_URL или --dsn")
    if a.batch_size < 1:
        p.error("batch-size должен быть положительным")
    print(json.dumps(load(a.folder, a.dsn, a.batch_size), ensure_ascii=False, indent=2))
