"""Run three end-to-end HTTP scenarios against a disposable demonstration database."""

import argparse
from datetime import date
from decimal import Decimal
import json
import os
from pathlib import Path
import secrets
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]


def run(base, password):
    results = {}

    def request(path, method="GET", payload=None, token=None, expected=200):
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        req = Request(
            base + path,
            data=json.dumps(payload).encode() if payload is not None else None,
            method=method,
            headers=headers,
        )
        try:
            with urlopen(req, timeout=15) as response:
                code, data = response.status, json.load(response)
        except HTTPError as response:
            code, data = response.code, json.load(response)
        if code != expected:
            raise AssertionError(
                f"{method} {path}: expected {expected}, got {code}: {data.get('detail')}"
            )
        return data

    assert request("/health")["database"] == "connected"
    assert len(request("/openapi.json")["paths"]) >= 25
    results["health_and_openapi"] = True
    manager = request(
        "/auth/login", "POST", {"email": "manager@bank.test", "password": password}
    )["token"]
    auditor = request(
        "/auth/login", "POST", {"email": "auditor@bank.test", "password": password}
    )["token"]
    uid = secrets.token_hex(5)
    customer_password = secrets.token_urlsafe(16)
    email = f"smoke{uid}@example.test"
    request(
        "/auth/register",
        "POST",
        {
            "email": email,
            "password": customer_password,
            "last_name": "Проверкин",
            "first_name": "Иван",
            "passport": "SMOKE" + uid,
            "phone": "+76" + f"{int(uid, 16):09d}"[-9:],
            "birth_date": "1985-01-01",
        },
        expected=201,
    )
    auth = request(
        "/auth/login", "POST", {"email": email, "password": customer_password}
    )
    token = auth["token"]
    client = auth["user"]["client_id"]
    today = str(date.today())
    accounts = []
    for suffix in ("A", "B"):
        accounts.append(
            request(
                "/accounts",
                "POST",
                {
                    "client_id": client,
                    "account_number": "SM" + suffix + uid,
                    "opened_at": today,
                },
                token,
                201,
            )["account_id"]
        )
    source, target = accounts
    app_id = request(
        "/applications",
        "POST",
        {
            "client_id": client,
            "product_id": 1,
            "account_id": source,
            "amount": "120000",
            "term_months": 12,
            "created_at": today,
        },
        token,
        201,
    )["application_id"]
    decision = {"employee_id": 1, "approve": True, "rate": "18", "decided_at": today}
    request(f"/applications/{app_id}/decision", "POST", decision, token, 403)
    loan = request(f"/applications/{app_id}/decision", "POST", decision, manager)[
        "loan_id"
    ]
    schedule = request(f"/loans/{loan}/schedule", token=token)
    assert len(schedule) == 12 and sum(
        Decimal(str(s["amount_due"])) for s in schedule
    ) == Decimal("141600")
    results["registration_to_issued_loan"] = {
        "passed": True,
        "schedule_items": 12,
        "total_due": "141600.00",
    }
    request(
        f"/loans/{loan}/payments", "POST", {"amount": "1000", "paid_at": today}, token
    )
    summary = request(f"/loans/{loan}", token=token)
    assert (
        Decimal(str(summary["paid"])) == 1000
        and Decimal(str(summary["remaining"])) == 140600
    )
    assert request(f"/loans/{loan}/payments", token=token)[0]["operation_id"]
    results["payment"] = {"passed": True, "paid": "1000.00", "remaining": "140600.00"}
    request(
        "/transfers",
        "POST",
        {"from_account": source, "to_account": target, "amount": "100", "on": today},
        token,
    )
    before = request(f"/accounts/{source}", token=token)["balance"]
    request(
        "/transfers",
        "POST",
        {
            "from_account": source,
            "to_account": target,
            "amount": "999999999",
            "on": today,
        },
        token,
        409,
    )
    assert request(f"/accounts/{source}", token=token)["balance"] == before
    assert Decimal(str(request(f"/accounts/{target}", token=token)["balance"])) == 100
    assert len(request(f"/accounts/{source}/history", token=token)) == 3
    results["transfer_and_rollback"] = {
        "passed": True,
        "source_after": str(before),
        "target_after": "100.00",
        "error_http": 409,
    }
    request("/accounts/1/history", token=token, expected=403)
    request(
        f"/accounts/{target}/deposits",
        "POST",
        {"amount": 10, "on": today},
        auditor,
        403,
    )
    reports = [
        "contracts",
        "clients_without_loans",
        "repeat_borrowers",
        "unpaid_contracts",
        "portfolio",
        "employee_rank",
        "payment_running",
        "monthly",
    ]
    for name in reports:
        request(f"/reports/{name}?on={today}", token=auditor)
    request("/reports/materialized/cashflow", token=auditor)
    request("/audit", token=auditor)
    request("/auth/logout", "POST", token=token)
    request("/auth/me", token=token, expected=401)
    results["access_and_analytics"] = {
        "passed": True,
        "analytical_reports": len(reports),
        "logout_revoked_session": True,
    }
    return {"date": today, "base": base, "checks": results, "passed": True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", default="http://127.0.0.1:8000")
    parser.add_argument(
        "--output", type=Path, default=ROOT / "reports/compose-smoke.json"
    )
    args = parser.parse_args()
    password = os.getenv("DEMO_PASSWORD")
    if not password:
        settings = dict(
            line.split("=", 1)
            for line in (ROOT / ".env").read_text().splitlines()
            if "=" in line
        )
        password = settings["DEMO_PASSWORD"]
    result = run(args.base, password)
    args.output.parent.mkdir(exist_ok=True)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2))
    print(json.dumps(result, ensure_ascii=False, indent=2))
