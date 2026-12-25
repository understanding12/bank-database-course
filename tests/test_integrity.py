from datetime import date
from decimal import Decimal
import psycopg
import pytest
from pipeline.validate import validate


def test_migration_preserves_lab_rows(c):
    assert c.execute(
        "SELECT loan_id FROM loan WHERE loan_id<=4 ORDER BY 1"
    ).fetchall() == [(1,), (2,), (3,), (4,)]
    assert (
        c.execute("SELECT count(*) FROM payment JOIN payment_schedule USING(schedule_id) WHERE loan_id<=4").fetchone()[0]
        == 10
    )
    assert (
        c.execute(
            "SELECT count(*) FROM loan WHERE loan_id<=4 AND application_id IS NOT NULL"
        ).fetchone()[0]
        == 4
    )


def test_issued_contract_atomic_and_exact_rounding(c, scenario):
    id = scenario["loan"]
    assert c.execute(
        "SELECT count(*),sum(amount_due) FROM payment_schedule WHERE loan_id=%s", (id,)
    ).fetchone() == (24, scenario["total"])
    assert c.execute(
        "SELECT balance FROM account WHERE account_id=%s", (scenario["account"],)
    ).fetchone()[0] == Decimal("200000")
    c.execute("SET CONSTRAINTS ALL IMMEDIATE")


@pytest.mark.parametrize(
    "client,employee,product,amount,rate,term",
    [
        (4, 1, 2, 100000, 20, 60),  # ипотека до 21 года
        (1, 1, 1, 100000, 30, 12),  # ставка выше действующей
        (3, 2, 1, 100000, 20, 12),  # сотрудник себе
        (1, 1, 1, 100000, 20, 5),  # срок продукта
        (1, 1, 3, 100000, 1, 6),  # ненулевая рассрочка
    ],
)
def test_application_issue_failure_rolls_back(
    c, client, employee, product, amount, rate, term
):
    before = c.execute("SELECT count(*) FROM loan").fetchone()[0]
    account = c.execute(
        "SELECT account_id FROM account WHERE client_id=%s AND account_type='client' LIMIT 1",
        (client,),
    ).fetchone()[0]
    with pytest.raises(psycopg.Error):
        with c.transaction():
            app = c.execute(
                "SELECT submit_application(%s,%s,%s,%s,%s,'2026-11-15')",
                (client, product, account, amount, term),
            ).fetchone()[0]
            c.execute(
                "SELECT decide_application(%s,%s,true,%s,'2026-11-15')",
                (app, employee, rate),
            )
    assert c.execute("SELECT count(*) FROM loan").fetchone()[0] == before


def test_issue_requires_approved_application(c):
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute("SELECT issue_loan(1,1,1,1,10000,20,12,'2026-11-15')")


def test_partial_payment_and_overpayment(c, scenario):
    c.execute("CALL make_payment(%s,100,'2026-02-01')", (scenario["loan"],))
    assert (
        c.execute(
            "SELECT paid FROM loan_balance WHERE loan_id=%s", (scenario["loan"],)
        ).fetchone()[0]
        == 100
    )
    before = c.execute("SELECT count(*) FROM bank_operation").fetchone()[0]
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute("CALL make_payment(%s,999999,'2026-02-01')", (scenario["loan"],))
    assert c.execute("SELECT count(*) FROM bank_operation").fetchone()[0] == before
    assert validate(c, date(2026, 11, 15))["passed"]


@pytest.mark.parametrize("amount", [0, -1, Decimal("0.001")])
def test_invalid_payment(c, scenario, amount):
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute(
                "CALL make_payment(%s,%s,'2026-02-01')", (scenario["loan"], amount)
            )


def test_full_advance_and_closed_guard(c, scenario):
    c.execute("SELECT deposit(%s,300000,'2026-01-01')", (scenario["account"],))
    c.execute(
        "CALL repay_early(%s,%s,'2026-01-01')", (scenario["loan"], scenario["total"])
    )
    assert (
        c.execute(
            "SELECT status FROM loan WHERE loan_id=%s", (scenario["loan"],)
        ).fetchone()[0]
        == "closed"
    )
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute("CALL make_payment(%s,1,'2026-02-01')", (scenario["loan"],))
    assert validate(c, date(2026, 11, 15))["passed"]


def test_transfer_failure_rolls_back_header_and_entries(c, scenario):
    target = c.execute(
        "SELECT open_account(%s,'TESTTARGET001','2020-01-01')", (scenario["client"],)
    ).fetchone()[0]
    before = c.execute("SELECT count(*) FROM bank_operation").fetchone()[0]
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute(
                "SELECT transfer(%s,%s,999999,'2026-11-15')",
                (scenario["account"], target),
            )
    assert c.execute("SELECT count(*) FROM bank_operation").fetchone()[0] == before


def test_ledger_immutable(c):
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute(
                "UPDATE ledger_entry SET amount_delta=amount_delta+1 WHERE entry_id=1"
            )


def test_unbalanced_operation_cannot_commit(c):
    with pytest.raises(psycopg.Error):
        with c.transaction():
            id = c.execute(
                "INSERT INTO bank_operation(operation_type) VALUES('deposit') RETURNING operation_id"
            ).fetchone()[0]
            c.execute(
                "INSERT INTO ledger_entry(operation_id,account_id,amount_delta) VALUES(%s,1,100)",
                (id,),
            )
            c.execute("SET CONSTRAINTS ALL IMMEDIATE")


def test_empty_operation_cannot_commit(c):
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute("INSERT INTO bank_operation(operation_type) VALUES('deposit')")
            c.execute("SET CONSTRAINTS ALL IMMEDIATE")


def test_rate_intervals_do_not_overlap(c):
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute(
                "INSERT INTO product_rate(product_id,max_rate,valid_from) VALUES(1,20,'2026-01-01')"
            )


def test_penalty_idempotent_and_historical(c, scenario):
    first = c.execute("SELECT accrue_penalties('2026-02-02')").fetchone()[0]
    assert first > 0
    assert c.execute("SELECT accrue_penalties('2026-02-02')").fetchone()[0] == 0
    amount = c.execute(
        "SELECT sum(p.amount) FROM penalty p JOIN payment_schedule s USING(schedule_id) WHERE s.loan_id=%s AND accrued_on='2026-02-02'",
        (scenario["loan"],),
    ).fetchone()[0]
    assert amount == Decimal("11.67")


def test_daily_job_executes(c, scenario):
    result = c.execute("SELECT run_daily('2026-02-02')").fetchone()[0]
    assert result["payments"] >= 1
    assert result["failed_loans"] == 0
    assert validate(c, date(2026, 2, 2))["passed"]


def test_audit_two_entities(c, scenario):
    names = {r[0] for r in c.execute("SELECT DISTINCT table_name FROM audit_log")}
    assert {"account", "loan"} <= names


def test_number_immutable(c, scenario):
    with pytest.raises(psycopg.Error):
        with c.transaction():
            c.execute(
                "UPDATE loan SET loan_id=999999 WHERE loan_id=%s", (scenario["loan"],)
            )


def test_app_role_cannot_modify_money_directly(c):
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        with c.transaction():
            c.execute("SET LOCAL ROLE bank_app")
            c.execute("UPDATE account SET balance=100 WHERE account_id=1")


def test_app_role_cannot_call_internal_transfer(c):
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        with c.transaction():
            c.execute("SET LOCAL ROLE bank_app")
            c.execute("SELECT post_transfer(5,1,1,'deposit','2026-11-15','',NULL)")


@pytest.mark.parametrize("table", ["app_user", "app_session"])
def test_runtime_cannot_read_credentials(c, table):
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        with c.transaction():
            c.execute("SET LOCAL ROLE bank_app")
            c.execute(
                psycopg.sql.SQL("SELECT * FROM {}").format(
                    psycopg.sql.Identifier(table)
                )
            )

def test_normalized_keys_and_owner(c, scenario):
    assert c.execute(
        """SELECT client_id,account_id,application_id,amount,term_months
           FROM v_contract WHERE loan_id=%s""", (scenario["loan"],)
    ).fetchone() == (scenario["client"],scenario["account"],scenario["application"],200000,24)
    for mutation, params in [
        ("UPDATE account SET client_id=2 WHERE account_id=%s", (scenario["account"],)),
        ("UPDATE loan_application SET amount=amount+1 WHERE application_id=%s", (scenario["application"],)),
        ("UPDATE loan SET application_id=1 WHERE loan_id=%s", (scenario["loan"],)),
    ]:
        with pytest.raises(psycopg.errors.RaiseException), c.transaction():
            c.execute(mutation,params)


def test_payment_key_and_schedule_partial_payment(c, scenario):
    for amount in (100, 200):
        c.execute("CALL make_payment(%s,%s,'2026-02-01')", (scenario["loan"],amount))
    assert c.execute(
        """SELECT count(DISTINCT operation_id),sum(amount) FROM payment
           JOIN payment_schedule USING(schedule_id) WHERE loan_id=%s AND payment_no=1""",
        (scenario["loan"],)
    ).fetchone() == (2,300)
    assert c.execute(
        """SELECT count(*) FROM payment p JOIN payment_schedule s USING(schedule_id)
           JOIN ledger_entry e USING(operation_id) WHERE s.loan_id=%s""",
        (scenario["loan"],)
    ).fetchone()[0] == 4


def test_v5_structure(c):
    keys = c.execute(
        """SELECT r.relname, array_agg(a.attname::text ORDER BY col.ord)
           FROM pg_constraint k JOIN pg_class r ON r.oid=k.conrelid
           CROSS JOIN LATERAL unnest(k.conkey) WITH ORDINALITY col(num,ord)
           JOIN pg_attribute a ON a.attrelid=r.oid AND a.attnum=col.num
           WHERE r.relname IN ('payment','penalty') AND k.contype='p'
           AND r.relnamespace='public'::regnamespace GROUP BY 1 ORDER BY 1"""
    ).fetchall()
    assert dict(keys)=={"payment":["operation_id"],"penalty":["schedule_id","accrued_on"]}
    assert not c.execute(
        """SELECT column_name FROM information_schema.columns WHERE table_schema='public' AND
        ((table_name='person' AND column_name='full_name')
        OR (table_name='loan_application' AND column_name='client_id')
        OR (table_name='loan' AND column_name IN
          ('employee_id','client_id','product_id','account_id','amount','term_months')))"""
    ).fetchall()
