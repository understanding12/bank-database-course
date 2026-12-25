from decimal import Decimal
import os
import secrets
import pytest
import psycopg

DSN = os.environ.get("TEST_DATABASE_URL")


@pytest.fixture
def c():
    if not DSN:
        pytest.skip("Нужна отдельная TEST_DATABASE_URL с чистым контрольным seed")
    conn = psycopg.connect(DSN)
    try:
        yield conn
    finally:
        conn.rollback()
        conn.close()


@pytest.fixture
def scenario(c):
    uid = secrets.token_hex(5)
    id = c.execute(
        "SELECT create_client(%s,%s,%s,'1980-01-01','2020-01-01')",
        ("Тестовый Клиент", f"TEST{uid}", None),
    ).fetchone()[0]
    acc = c.execute(
        "SELECT open_account(%s,%s,'2020-01-01')", (id, "TESTACC" + uid)
    ).fetchone()[0]
    application = c.execute(
        "SELECT submit_application(%s,1,%s,200000,24,'2026-01-01')", (id, acc)
    ).fetchone()[0]
    loan = c.execute(
        "SELECT decide_application(%s,1,true,20,'2026-01-01')", (application,)
    ).fetchone()[0]
    return {
        "client": id,
        "account": acc,
        "application": application,
        "loan": loan,
        "total": Decimal("280000.00"),
    }
