import os
from datetime import date
from decimal import Decimal
import secrets
import pytest
from fastapi.testclient import TestClient
from app.main import app


@pytest.fixture(scope="module")
def api():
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


def test_authentication(api):
    c, h = api
    assert c.get("/clients").status_code == 401
    assert c.get("/clients", headers={"Authorization": "Bearer bad"}).status_code == 401


def test_client_cannot_see_other_clients(api):
    c, h = api
    assert c.get("/clients/2", headers=h["client"]).status_code == 403
    assert len(c.get("/clients", headers=h["client"]).json()) == 1


def test_auditor_read_only(api):
    c, h = api
    assert c.get("/audit", headers=h["auditor"]).status_code == 200
    assert (
        c.post(
            "/accounts/1/deposits",
            headers=h["auditor"],
            json={"amount": "10", "on": "2026-11-15"},
        ).status_code
        == 403
    )


def test_input_validation(api):
    c, h = api
    assert (
        c.post(
            "/loans/1/payments",
            headers=h["client"],
            json={"amount": "-1", "paid_at": "2026-11-15"},
        ).status_code
        == 422
    )
    assert (
        c.get("/clients?sort=passport;DROP TABLE loan", headers=h["admin"]).status_code
        == 422
    )


def test_crud_clients_and_accounts(api):
    c, h = api
    head = h["admin"]
    uid = secrets.token_hex(5)
    payload = {
        "full_name": "Тест CRUD",
        "passport": "API" + uid,
        "phone": "+70001234567",
        "birth_date": "1980-01-01",
        "registered_at": "2020-01-01",
    }
    r = c.post("/clients", headers=head, json=payload)
    assert r.status_code == 201, r.text
    id = r.json()["client_id"]
    assert c.get(f"/clients/{id}", headers=head).status_code == 200
    assert (
        c.patch(
            f"/clients/{id}",
            headers=head,
            json={"full_name": "Изменённый тест", "phone": "+70001234567"},
        ).status_code
        == 200
    )
    a = c.post(
        "/accounts",
        headers=head,
        json={
            "client_id": id,
            "account_number": "APICRUD" + uid,
            "opened_at": "2020-01-01",
        },
    )
    assert a.status_code == 201, a.text
    acc = a.json()["account_id"]
    assert (
        c.patch(
            f"/accounts/{acc}", headers=head, json={"account_number": "APIMOD" + uid}
        ).status_code
        == 200
    )
    assert c.delete(f"/accounts/{acc}", headers=head).status_code == 200
    assert c.delete(f"/clients/{id}", headers=head).status_code == 200
    assert c.get(f"/clients/{id}", headers=head).status_code == 404


def test_three_end_to_end_scenarios(api):
    c, h = api
    head = h["admin"]
    uid = secrets.token_hex(5)
    person = {
        "full_name": "Тест сценария",
        "passport": "E2E" + uid,
        "phone": "+70001234568",
        "birth_date": "1980-01-01",
        "registered_at": "2020-01-01",
    }
    id = c.post("/clients", headers=head, json=person).json()["client_id"]
    acc = c.post(
        "/accounts",
        headers=head,
        json={
            "client_id": id,
            "account_number": "E2E" + uid,
            "opened_at": "2020-01-01",
        },
    ).json()["account_id"]
    r = c.post(
        "/applications",
        headers=head,
        json={
            "client_id": id,
            "account_id": acc,
            "product_id": 1,
            "amount": "120000",
            "term_months": 12,
            "created_at": "2026-01-01",
        },
    )
    assert r.status_code == 201, r.text
    aid = r.json()["application_id"]
    assert (
        c.patch(
            f"/applications/{aid}",
            headers=head,
            json={"amount": "120000", "term_months": 12},
        ).status_code
        == 200
    )
    r = c.post(
        f"/applications/{aid}/decision",
        headers=head,
        json={
            "employee_id": 1,
            "approve": True,
            "rate": "18",
            "decided_at": "2026-01-01",
        },
    )
    assert r.status_code == 200, r.text
    loan = r.json()["loan_id"]
    assert c.get(f"/loans/{loan}/schedule", headers=head).status_code == 200
    r = c.post(
        f"/loans/{loan}/payments",
        headers=head,
        json={"amount": "1000", "paid_at": "2026-02-01"},
    )
    assert r.status_code == 200, r.text
    r = c.post(
        "/transfers",
        headers=head,
        json={
            "from_account": acc,
            "to_account": 1,
            "amount": "100",
            "on": "2026-02-01",
        },
    )
    assert r.status_code == 200, r.text
    before = c.get(f"/accounts/{acc}", headers=head).json()["balance"]
    r = c.post(
        "/transfers",
        headers=head,
        json={
            "from_account": acc,
            "to_account": 1,
            "amount": "999999999",
            "on": "2026-02-01",
        },
    )
    assert r.status_code == 409, r.text
    assert c.get(f"/accounts/{acc}", headers=head).json()["balance"] == before


def test_openapi_and_reports(api):
    c, h = api
    assert len(c.get("/openapi.json").json()["paths"]) >= 20
    for name in [
        "portfolio",
        "contracts",
        "monthly",
        "employee_rank",
        "clients_without_loans",
        "repeat_borrowers",
        "unpaid_contracts",
        "payment_running",
    ]:
        r = c.get("/reports/" + name, headers=h["admin"])
        assert r.status_code == 200, r.text


def test_registration_login_and_logout(api):
    c, h = api
    uid = secrets.token_hex(5)
    payload = {
        "email": f"{uid}@example.test",
        "password": secrets.token_urlsafe(16),
        "full_name": "Тест регистрации",
        "passport": "REG" + uid,
        "phone": "+78" + f"{int(uid, 16):09d}"[-9:],
        "birth_date": "1980-01-01",
    }
    assert (
        c.post("/auth/register", json={**payload, "role": "admin"}).status_code == 422
    )
    r = c.post("/auth/register", json=payload)
    assert r.status_code == 201, r.text
    duplicate = c.post(
        "/auth/register",
        json={
            **payload,
            "passport": "DUP" + uid,
            "phone": "+77" + f"{int(uid, 16):09d}"[-9:],
        },
    )
    assert duplicate.status_code == 409
    assert len(c.get("/clients?q=Тест регистрации", headers=h["admin"]).json()) == 1
    assert (
        c.post(
            "/auth/login",
            json={"email": payload["email"], "password": "invalid-password"},
        ).status_code
        == 401
    )
    r = c.post(
        "/auth/login", json={"email": payload["email"], "password": payload["password"]}
    )
    assert r.status_code == 200, r.text
    login = r.json()
    assert login["user"]["role"] == "client" and "password_hash" not in login["user"]
    head = {"Authorization": "Bearer " + login["token"]}
    assert (
        c.get("/auth/me", headers=head).json()["user_id"] == r.json()["user"]["user_id"]
    )
    assert c.get("/audit", headers=head).status_code == 403
    r = c.post(
        "/accounts",
        headers=head,
        json={
            "client_id": login["user"]["client_id"],
            "account_number": "REGACC" + uid,
            "opened_at": str(date.today()),
        },
    )
    assert r.status_code == 201, r.text
    assert c.post("/auth/logout", headers=head).status_code == 200
    assert c.get("/auth/me", headers=head).status_code == 401


def test_live_roles_issue_and_repay(api):
    c, h = api
    today = str(date.today())
    uid = secrets.token_hex(5)
    reg = {
        "email": f"role{uid}@example.test",
        "password": secrets.token_urlsafe(16),
        "full_name": "Проверка ролей",
        "passport": "ROLE" + uid,
        "phone": "+79" + f"{int(uid, 16):09d}"[-9:],
        "birth_date": "1980-01-01",
    }
    assert c.post("/auth/register", json=reg).status_code == 201
    login = c.post(
        "/auth/login", json={"email": reg["email"], "password": reg["password"]}
    ).json()
    customer = {"Authorization": "Bearer " + login["token"]}
    cid = login["user"]["client_id"]
    source = c.post(
        "/accounts",
        headers=customer,
        json={"client_id": cid, "account_number": "ROLEA" + uid, "opened_at": today},
    ).json()["account_id"]
    target = c.post(
        "/accounts",
        headers=customer,
        json={"client_id": cid, "account_number": "ROLEB" + uid, "opened_at": today},
    ).json()["account_id"]
    assert (
        c.post(
            "/accounts",
            headers=customer,
            json={"client_id": 1, "account_number": "OTHER" + uid, "opened_at": today},
        ).status_code
        == 403
    )
    app = c.post(
        "/applications",
        headers=customer,
        json={
            "client_id": cid,
            "account_id": source,
            "product_id": 1,
            "amount": "120000",
            "term_months": 12,
            "created_at": today,
        },
    )
    assert app.status_code == 201, app.text
    aid = app.json()["application_id"]
    decision = {"employee_id": 1, "approve": True, "rate": "18", "decided_at": today}
    assert (
        c.post(
            f"/applications/{aid}/decision", headers=customer, json=decision
        ).status_code
        == 403
    )
    assert (
        c.post(
            f"/applications/{aid}/decision",
            headers=h["manager"],
            json={**decision, "employee_id": 2},
        ).status_code
        == 403
    )
    r = c.post(f"/applications/{aid}/decision", headers=h["manager"], json=decision)
    assert r.status_code == 200, r.text
    loan = r.json()["loan_id"]
    assert len(c.get(f"/loans/{loan}/schedule", headers=customer).json()) == 12
    assert (
        c.post(
            f"/loans/{loan}/payments",
            headers=customer,
            json={"amount": "1000", "paid_at": today},
        ).status_code
        == 200
    )
    assert Decimal(
        str(c.get(f"/loans/{loan}/payments", headers=customer).json()[0]["amount"])
    ) == Decimal("1000.00")
    assert (
        c.post(
            "/transfers",
            headers=customer,
            json={
                "from_account": source,
                "to_account": target,
                "amount": "100",
                "on": today,
            },
        ).status_code
        == 200
    )
    assert Decimal(
        str(c.get(f"/accounts/{target}", headers=customer).json()["balance"])
    ) == Decimal("100.00")
    assert c.get(f"/accounts/{source}/history", headers=customer).status_code == 200
    before = c.get(f"/accounts/{source}", headers=customer).json()["balance"]
    assert (
        c.post(
            "/transfers",
            headers=customer,
            json={
                "from_account": source,
                "to_account": target,
                "amount": "999999999",
                "on": today,
            },
        ).status_code
        == 409
    )
    assert c.get(f"/accounts/{source}", headers=customer).json()["balance"] == before
    assert c.get("/accounts/1/history", headers=customer).status_code == 403
