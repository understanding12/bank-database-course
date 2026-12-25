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
        "SELECT create_client('Тест',%s,NULL,%s,%s,'1980-01-01','2020-01-01')",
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


@pytest.fixture(scope="module")
def api():
    from fastapi.testclient import TestClient
    from app.main import app

    dsn = os.environ.get("TEST_APP_DATABASE_URL")
    password = os.environ.get("DEMO_PASSWORD")
    if not dsn or not password:
        pytest.skip("Нужны TEST_APP_DATABASE_URL и DEMO_PASSWORD для контрольной базы")
    old = os.environ.get("DATABASE_URL")
    os.environ["DATABASE_URL"] = dsn
    try:
        with TestClient(app) as client:
            headers = {}
            for role in ("admin", "manager", "client", "auditor"):
                response = client.post(
                    "/auth/login",
                    json={"email": f"{role}@bank.test", "password": password},
                )
                assert response.status_code == 200, response.text
                headers[role] = {"Authorization": "Bearer " + response.json()["token"]}
            yield client, headers
    finally:
        if old is None:
            os.environ.pop("DATABASE_URL", None)
        else:
            os.environ["DATABASE_URL"] = old
