from datetime import date
from decimal import Decimal
import secrets

import psycopg
import pytest


def new_application(c, headers, **overrides):
    values = {
        "client_id": 1,
        "account_id": 1,
        "product_id": 1,
        "amount": 120000,
        "term_months": 12,
    }
    return c.post("/applications", headers=headers, json={**values, **overrides})


def test_account_selection_and_ownership(api):
    c, h = api
    manager = h["manager"]
    accounts = c.get("/accounts?client_id=1", headers=manager).json()
    assert accounts and all(row["client_id"] == 1 for row in accounts)
    assert all(row["account_number"] for row in accounts)
    foreign = c.get("/accounts?client_id=2", headers=manager).json()[0]
    assert (
        new_application(c, manager, account_id=foreign["account_id"]).status_code == 409
    )
    assert (
        new_application(c, h["client"], account_id=foreign["account_id"]).status_code
        == 403
    )
    assert new_application(c, manager, account_id="ACC12345678").status_code == 422


def test_generated_account_and_booking_date(api):
    c, h = api
    result = c.post(
        "/accounts",
        headers=h["client"],
        json={
            "client_id": 1,
            "account_number": "USERCHOICE",
            "opened_at": "2001-01-01",
        },
    )
    assert result.status_code == 201, result.text
    data = result.json()
    assert data["account_number"].startswith("ACC")
    row = c.get(f"/accounts/{data['account_id']}", headers=h["client"]).json()
    assert row["account_number"] == data["account_number"]
    assert row["opened_at"] == str(date.today())


def test_rejection_is_atomic_and_visible(api):
    c, h = api
    response = new_application(c, h["client"])
    assert response.status_code == 201, response.text
    aid = response.json()["application_id"]
    route = f"/applications/{aid}"
    choice = {"employee_id": 1, "approve": False}
    for reason in ["", "   ", "я" * 501]:
        assert (
            c.post(
                route + "/decision",
                headers=h["manager"],
                json={**choice, "reason": reason},
            ).status_code
            == 422
        )
    assert c.get(route, headers=h["client"]).json()["status"] == "new"
    reason = "Не подтверждён доход"
    r = c.post(
        route + "/decision",
        headers=h["manager"],
        json={**choice, "reason": " " + reason + " "},
    )
    assert r.status_code == 200 and r.json()["loan_id"] is None
    row = c.get(route, headers=h["client"]).json()
    assert row["status"] == "rejected" and row["rejection_reason"] == reason
    assert (
        c.post(
            route + "/decision",
            headers=h["manager"],
            json={**choice, "reason": "Другая причина"},
        ).status_code
        == 409
    )
    assert c.get(route, headers=h["client"]).json()["rejection_reason"] == reason


@pytest.mark.parametrize("url", ["/applications", "/loans"])
def test_product_filter_before_pagination(api, url):
    c, h = api
    for role in ("auditor", "manager", "admin", "client"):
        for product in (1, 2, 3):
            rows = c.get(
                url, headers=h[role], params={"product_id": product, "limit": 1}
            ).json()
            if role == "auditor":
                assert rows
            for row in rows:
                assert row["product_id"] == product and row["product_title"]
                if role == "client":
                    assert row["client_id"] == 1
                if url == "/applications":
                    assert row["account_number"]
    assert c.get(url + "?product_id=0", headers=h["manager"]).status_code == 422
    assert c.get(url + "?product_id=99999", headers=h["manager"]).json() == []


def test_installment_limit_cannot_be_backdated(api):
    c, h = api
    result = new_application(
        c,
        h["client"],
        product_id=3,
        term_months=6,
        amount="300000.01",
        created_at="2025-01-01",
    )
    assert result.status_code == 409 and "300" in result.json()["detail"]
    r = new_application(c, h["client"], product_id=3, term_months=6, amount=300000)
    assert r.status_code == 201
    path = f"/applications/{r.json()['application_id']}"
    assert (
        c.patch(
            path, headers=h["client"], json={"amount": 300001, "term_months": 6}
        ).status_code
        == 409
    )
    assert c.get(path, headers=h["client"]).json()["amount"] in (300000, "300000.00")
    assert c.delete(path, headers=h["client"]).status_code == 200


@pytest.mark.parametrize("years,allowed", [(55, True), (56, False)])
def test_mortgage_age_on_application(c, years, allowed):
    key = secrets.token_hex(6)
    client = c.execute(
        """SELECT create_client('Тест',%s,NULL,%s,NULL,(CURRENT_DATE-make_interval(years=>%s))::date,CURRENT_DATE)""",
        ("Проверка возраста", "AGE" + key, years),
    ).fetchone()[0]
    account = c.execute(
        "SELECT open_account(%s,%s,CURRENT_DATE)", (client, "AGE" + key)
    ).fetchone()[0]

    def apply():
        return c.execute(
            "SELECT submit_application(%s,2,%s,1500000,60,CURRENT_DATE)",
            (client, account),
        ).fetchone()[0]

    if allowed:
        assert apply()
    else:
        with pytest.raises(psycopg.Error, match="55"):
            apply()


def test_phone_format_and_duplicate(api):
    c, h = api
    uid = secrets.token_hex(5)
    base = {
        "full_name": "Контроль телефона",
        "passport": "PX" + uid,
        "birth_date": "1988-02-01",
    }
    for phone in ["+7999", "12345678901", "+799912345678"]:
        assert (
            c.post(
                "/clients", headers=h["manager"], json={**base, "phone": phone}
            ).status_code
            == 422
        )
    payload = {**base, "phone": "89" + str(int(uid, 16)).zfill(9)[-9:]}
    assert c.post("/clients", headers=h["manager"], json=payload).status_code == 201
    dup = c.post(
        "/clients", headers=h["manager"], json={**payload, "passport": "PY" + uid}
    )
    assert dup.status_code == 409 and "телефон" in dup.json()["detail"]


def test_trigger_preserves_phone_rule(c):
    with pytest.raises(psycopg.errors.CheckViolation):
        c.execute("UPDATE person SET phone='123456789' WHERE person_id=1")


def test_manager_cannot_choose_another_account_owner(api):
    client, headers = api
    other = client.get("/accounts?client_id=2", headers=headers["manager"]).json()[0]
    result = new_application(client, headers["manager"], account_id=other["account_id"])
    assert result.status_code == 409 and "клиент" in result.json()["detail"]


def test_application_rejection_rolls_back_when_employee_is_invalid(c):
    aid = c.execute(
        "SELECT submit_application(1,1,1,120000,12,CURRENT_DATE)"
    ).fetchone()[0]
    with pytest.raises(psycopg.Error, match="Сотрудник"):
        with c.transaction():
            c.execute(
                "SELECT reject_application(%s,2147483647,'Недостаточно данных')", (aid,)
            )
    assert c.execute(
        "SELECT status,rejection_reason,decided_by,decided_at FROM loan_application WHERE application_id=%s",
        (aid,),
    ).fetchone() == ("new", None, None, None)


def test_split_name_and_optional_patronymic(api):
    c,h=api
    u=secrets.token_hex(5)
    payload={"last_name":"Смирнова-Ли","first_name":"Анна","middle_name":"",
             "passport":"FIO"+u, "phone":"+79"+str(int(u,16)).zfill(9)[-9:],
             "birth_date":"1985-03-15"}
    headers=h["manager"]
    for field in ("first_name","last_name"):
        assert c.post("/clients",headers=headers,json={**payload,field:"  "}).status_code==422
    response=c.post("/clients",headers=headers,json=payload)
    assert response.status_code==201, response.text
    route="/clients/"+str(response.json()["client_id"])
    row=c.get(route,headers=headers).json()
    assert row["middle_name"] is None and row["full_name"]=="Смирнова-Ли Анна"
    edit={k:row[k] for k in ("last_name","first_name","phone")}
    assert c.patch(route,headers=headers,json={**edit,"middle_name":"Игоревна"}).status_code==200
    assert c.get(route,headers=headers).json()["full_name"]=="Смирнова-Ли Анна Игоревна"


def test_new_owner_visibility_through_account(api):
    c,h=api
    acc=c.get("/accounts?client_id=2", headers=h["manager"]).json()[0]
    r=new_application(c,h["manager"],client_id=2,account_id=acc["account_id"])
    assert r.status_code==201, r.text
    url=f"/applications/{r.json()['application_id']}"
    assert c.get(url,headers=h["manager"]).json()["client_id"]==2
    assert c.get(url,headers=h["client"]).status_code==403
    assert c.delete(url,headers=h["client"]).status_code==403
    assert c.delete(url,headers=h["manager"]).status_code==200


def test_manager_opens_additional_account_with_existing_application(api):
    c, h = api
    manager = h["manager"]
    first = new_application(c, manager)
    assert first.status_code == 201, first.text
    url = f"/applications/{first.json()['application_id']}"
    original = c.get(url, headers=manager).json()

    opened = c.post("/accounts", headers=manager, json={"client_id": 1})
    assert opened.status_code == 201, opened.text
    account = opened.json()
    assert account["account_id"] != original["account_id"]
    own = c.get("/accounts?client_id=1&limit=100", headers=h["client"]).json()
    assert {original["account_id"], account["account_id"]} <= {
        row["account_id"] for row in own
    }
    second = new_application(c, manager, account_id=account["account_id"])
    assert second.status_code == 201, second.text
    new_url = f"/applications/{second.json()['application_id']}"
    updated = c.get(new_url, headers=manager).json()
    assert updated["client_id"] == original["client_id"] == 1
    assert updated["account_id"] == account["account_id"]
    assert c.get(url, headers=manager).json() == original


def test_rejected_application_shows_only_current_client_arrears(api):
    c, h = api
    manager = h["manager"]
    aid = new_application(c, h["client"]).json()["application_id"]
    route = f"/applications/{aid}"
    result = c.post(
        route + "/decision", headers=manager,
        json={"employee_id": 1, "approve": False, "reason": "Проверка дохода"},
    )
    assert result.status_code == 200
    report = c.get("/reports/contracts?limit=100", headers=manager).json()
    fields = ("loan_id", "status", "title", "amount", "past_due")
    expected = [
        {key: row[key] for key in fields} for row in report
        if row["client_id"] == 1 and row["status"] == "overdue"
    ]
    data = c.get(route + "/arrears", headers=h["client"]).json()
    assert data == c.get(route + "/arrears", headers=manager).json()
    assert data["contracts"] == expected
    assert data["on"] == date.today().isoformat()
    schedule = c.get("/loans/1/schedule", headers=manager).json()
    due = sum(Decimal(str(item["remaining"])) for item in schedule if item["due_date"] < data["on"])
    assert due > 0
    contract = next(row for row in expected if row["loan_id"] == 1)
    assert Decimal(str(contract["past_due"])) == due
    assert c.get(route, headers=manager).json()["rejection_reason"] == "Проверка дохода"


def test_arrears_access_and_closed_contract(api):
    c, h = api
    manager = h["manager"]
    account = c.get("/accounts?client_id=3", headers=manager).json()[0]
    res = new_application(c, manager, client_id=3, account_id=account["account_id"])
    assert res.status_code == 201, res.text
    route = f"/applications/{res.json()['application_id']}/arrears"
    assert c.get(route, headers=h["client"]).status_code == 403
    assert c.get(route, headers=manager).json()["contracts"] == []


def test_manager_uses_client_id_for_second_account(api):
    c, h = api
    manager = h["manager"]
    accounts = c.get("/accounts?limit=100", headers=manager).json()
    owner = next(a["client_id"] for a in accounts if a["account_type"] == "client")
    before = {a["account_id"] for a in accounts if a["client_id"] == owner}
    assert before
    missing = {"client_id": 2147483647}
    response = c.post("/accounts", headers=manager, json=missing)
    assert response.status_code == 404
    assert "Клиент" in response.json()["detail"]
    assert c.post("/accounts", headers=h["client"], json=missing).status_code == 403
    assert c.post("/accounts", headers=h["auditor"], json={"client_id": owner}).status_code == 403
    assert c.get(f"/clients/{owner}", headers=manager).json()["full_name"]
    result = c.post("/accounts", headers=manager, json={"client_id": owner})
    assert result.status_code == 201, result.text
    new_id = result.json()["account_id"]
    assert new_id not in before
    rows = c.get(f"/accounts?client_id={owner}&limit=100", headers=manager).json()
    assert {row["account_id"] for row in rows} == before | {new_id}
    assert all(row["client_id"] == owner for row in rows)
