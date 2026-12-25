import secrets
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Annotated, Literal

import psycopg
from fastapi import Depends, FastAPI, HTTPException, Query
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from app.auth import PersonName, identity, router as auth_router
from app.db import allowed, check_client, check_object, database

app = FastAPI(
    title="Банковская система кредитования",
    version="5.0.0",
    description="Банковское кредитование с простыми процентами. Операционные даты определяет PostgreSQL.",
)
app.include_router(auth_router)
STATIC = Path(__file__).parent / "static"
app.mount("/static", StaticFiles(directory=STATIC), name="static")

Phone = Annotated[str, StringConstraints(pattern=r"^(\+7|8)[0-9]{10}$")]
AccountNumber = Annotated[str, StringConstraints(pattern=r"^[A-Za-z0-9]{5,20}$")]
Money = Annotated[Decimal, Field(gt=0, max_digits=14, decimal_places=2)]
Limit = Annotated[int, Query(ge=1, le=100)]
Offset = Annotated[int, Query(ge=0)]
Direction = Literal["asc", "desc"]
ApplicationStatus = Literal["new", "approved", "rejected"]
LoanStatus = Literal["active", "overdue", "closed"]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid")


class ClientCreate(Input, PersonName):
    passport: Annotated[
        str, StringConstraints(strip_whitespace=True, min_length=3, max_length=20)
    ]
    phone: Phone
    birth_date: date
    registered_at: date = Field(
        default_factory=date.today,
        deprecated=True,
        description="Операционная дата задаётся сервером. Поле оставлено для совместимости.",
    )


class ClientUpdate(Input, PersonName):
    phone: Phone


class AccountCreate(Input):
    client_id: int = Field(gt=0, le=2147483647)
    account_number: AccountNumber | None = None
    opened_at: date = Field(
        default_factory=date.today,
        deprecated=True,
        description="Операционная дата задаётся сервером. Поле оставлено для совместимости.",
    )


class AccountUpdate(Input):
    account_number: AccountNumber


class ApplicationCreate(Input):
    client_id: int = Field(gt=0, le=2147483647)
    product_id: int = Field(gt=0, le=2147483647)
    account_id: int = Field(gt=0, le=2147483647)
    amount: Money
    term_months: int = Field(ge=6, le=300)
    created_at: date = Field(
        default_factory=date.today,
        deprecated=True,
        description="Операционная дата задаётся сервером. Поле оставлено для совместимости.",
    )


class ApplicationUpdate(Input):
    amount: Money
    term_months: int = Field(ge=6, le=300)


class Decision(Input):
    employee_id: int = Field(gt=0, le=2147483647)
    approve: bool
    rate: Decimal | None = Field(
        default=None, ge=0, le=40, max_digits=5, decimal_places=2
    )
    decided_at: date = Field(
        default_factory=date.today,
        deprecated=True,
        description="Операционная дата задаётся сервером. Поле оставлено для совместимости.",
    )
    reason: str = Field(default="", max_length=500)


class Payment(Input):
    amount: Money
    paid_at: date = Field(
        default_factory=date.today,
        deprecated=True,
        description="Операционная дата задаётся сервером. Поле оставлено для совместимости.",
    )


class Deposit(Input):
    amount: Money
    on: date = Field(
        default_factory=date.today,
        deprecated=True,
        description="Операционная дата задаётся сервером. Поле оставлено для совместимости.",
    )


class Transfer(Deposit):
    from_account: int = Field(gt=0, le=2147483647)
    to_account: int = Field(gt=0, le=2147483647)


@app.exception_handler(psycopg.Error)
async def database_error(request, error):
    message = (
        error.diag.message_primary
        if error.sqlstate == "P0001"
        else {
            "23505": "Такая запись уже существует",
            "23503": "Связанный объект отсутствует или используется",
            "23514": "Нарушено бизнес-ограничение (проверьте сумму, остаток и данные)",
            "23502": "Не заполнено обязательное поле",
            "42501": "Операция запрещена правами БД",
            "40P01": "Конфликт операций, повторите запрос",
            "40001": "Конфликт транзакций, повторите запрос",
        }.get(error.sqlstate, "Ошибка базы данных")
    )
    if (
        error.sqlstate == "23503"
        and error.diag.constraint_name == "account_client_id_fkey"
        and request.method == "POST"
        and request.url.path == "/accounts"
    ):
        message = "Клиент с таким ID не найден. Проверьте ID в разделе «Клиенты»."
        return JSONResponse(status_code=404, content={"detail": message})
    if error.sqlstate == "23505":
        name = error.diag.constraint_name or ""
        if "email" in name:
            message = "Такая почта уже зарегистрирована"
        elif "phone" in name:
            message = "Клиент с таким телефоном уже есть"
        elif "passport" in name:
            message = "Клиент с таким паспортом уже есть"
    code = (
        409
        if error.sqlstate
        and (error.sqlstate.startswith(("23", "40")) or error.sqlstate == "P0001")
        else 503
    )
    return JSONResponse(
        status_code=code, content={"detail": message, "sqlstate": error.sqlstate}
    )


@app.get("/", include_in_schema=False)
def index():
    return FileResponse(STATIC / "index.html")


@app.get("/health", tags=["Состояние"])
def health():
    with database() as connection:
        connection.execute("SELECT 1").fetchone()
    return {"status": "ok", "database": "connected"}


@app.get("/clients", tags=["Клиенты"])
def clients(
    q: str = "",
    sort: Literal["client_id", "full_name"] = "client_id",
    direction: Direction = "asc",
    limit: Limit = 20,
    offset: Offset = 0,
    user=Depends(identity),
):
    owner = user["client_id"] if user["role"] == "client" else None
    with database(user) as connection:
        return connection.execute(
            f"""SELECT c.client_id,p.last_name,p.first_name,p.middle_name,p.full_name,p.phone,p.birth_date,c.registered_at
                FROM client c JOIN v_person p USING(person_id)
                WHERE p.full_name ILIKE %s AND (%s::int IS NULL OR c.client_id=%s)
                ORDER BY {sort} {direction},c.client_id LIMIT %s OFFSET %s""",
            (f"%{q}%", owner, owner, limit, offset),
        ).fetchall()


@app.post("/clients", status_code=201, tags=["Клиенты"])
def add_client(data: ClientCreate, user=Depends(identity)):
    allowed(user, "manager", "admin")
    with database(user) as connection:
        return connection.execute(
            "SELECT create_client(%s,%s,%s,%s,%s,%s,CURRENT_DATE) AS client_id",
            (
                data.last_name, data.first_name, data.middle_name,
                data.passport,
                data.phone,
                data.birth_date,
            ),
        ).fetchone()


@app.get("/clients/{client_id}", tags=["Клиенты"])
def client(client_id: int, user=Depends(identity)):
    with database(user) as connection:
        check_object(connection, user, "client", "client_id", client_id)
        return connection.execute(
            """SELECT c.client_id,p.last_name,p.first_name,p.middle_name,p.full_name,p.phone,p.birth_date,c.registered_at
            FROM client c JOIN v_person p USING(person_id) WHERE client_id=%s""",
            (client_id,),
        ).fetchone()


@app.patch("/clients/{client_id}", tags=["Клиенты"])
def change_client(client_id: int, data: ClientUpdate, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    with database(user) as connection:
        check_object(connection, user, "client", "client_id", client_id)
        connection.execute(
            "SELECT update_client(%s,%s,%s,%s,%s)", (client_id, data.last_name, data.first_name, data.middle_name, data.phone)
        )
    return {"updated": True}


@app.delete("/clients/{client_id}", tags=["Клиенты"])
def remove_client(client_id: int, user=Depends(identity)):
    allowed(user, "admin")
    with database(user) as connection:
        check_object(connection, user, "client", "client_id", client_id)
        connection.execute("SELECT delete_client(%s)", (client_id,))
    return {"deleted": True}


@app.get("/accounts", tags=["Счета"])
def accounts(
    client_id: Annotated[int | None, Query(gt=0, le=2147483647)] = None,
    q: str = "",
    sort: Literal["account_id", "balance", "opened_at"] = "account_id",
    direction: Direction = "asc",
    limit: Limit = 20,
    offset: Offset = 0,
    user=Depends(identity),
):
    if user["role"] == "client":
        client_id = user["client_id"]
    with database(user) as connection:
        return connection.execute(
            f"""SELECT * FROM account WHERE (%s::int IS NULL OR client_id=%s)
            AND account_number ILIKE %s ORDER BY {sort} {direction}, account_id LIMIT %s OFFSET %s""",
            (client_id, client_id, f"%{q}%", limit, offset),
        ).fetchall()


@app.post("/accounts", status_code=201, tags=["Счета"])
def add_account(data: AccountCreate, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    check_client(user, data.client_id)
    number = data.account_number

    if user["role"] == "client" or not number:
        number = f"ACC{secrets.randbelow(10**14):014d}"
    with database(user) as connection:
        result = connection.execute(
            "SELECT open_account(%s,%s,CURRENT_DATE) AS account_id",
            (data.client_id, number),
        ).fetchone()
        return {**result, "account_number": number}


@app.get("/accounts/{account_id}", tags=["Счета"])
def account(account_id: int, user=Depends(identity)):
    with database(user) as connection:
        return check_object(connection, user, "account", "account_id", account_id)


@app.patch("/accounts/{account_id}", tags=["Счета"])
def change_account(account_id: int, data: AccountUpdate, user=Depends(identity)):
    allowed(user, "manager", "admin")
    with database(user) as connection:
        check_object(connection, user, "account", "account_id", account_id)
        connection.execute(
            "SELECT update_account(%s,%s)", (account_id, data.account_number)
        )
    return {"updated": True}


@app.delete("/accounts/{account_id}", tags=["Счета"])
def remove_account(account_id: int, user=Depends(identity)):
    allowed(user, "admin")
    with database(user) as connection:
        check_object(connection, user, "account", "account_id", account_id)
        connection.execute("SELECT delete_account(%s)", (account_id,))
    return {"deleted": True}


@app.get("/accounts/{account_id}/history", tags=["Счета"])
def history(
    account_id: int, limit: Limit = 20, offset: Offset = 0, user=Depends(identity)
):
    with database(user) as connection:
        check_object(connection, user, "account", "account_id", account_id)
        return connection.execute(
            """SELECT e.entry_id,e.operation_id,o.operation_type,o.created_at,e.amount_delta
            FROM ledger_entry e JOIN bank_operation o USING(operation_id) WHERE e.account_id=%s
            ORDER BY e.entry_id DESC LIMIT %s OFFSET %s""",
            (account_id, limit, offset),
        ).fetchall()


@app.get("/products", tags=["Продукты"])
def products(user=Depends(identity)):
    with database(user) as connection:
        return connection.execute("""SELECT p.*,r.max_rate FROM loan_product p
            LEFT JOIN product_rate r ON r.product_id=p.product_id AND r.valid_from<=CURRENT_DATE
            AND (r.valid_to IS NULL OR CURRENT_DATE<r.valid_to) ORDER BY p.product_id""").fetchall()


@app.get("/applications", tags=["Заявки"])
def applications(
    status: ApplicationStatus | None = None,
    client_id: Annotated[int | None, Query(gt=0, le=2147483647)] = None,
    product_id: Annotated[int | None, Query(gt=0, le=2147483647)] = None,
    sort: Literal["application_id", "created_at", "amount"] = "application_id",
    direction: Direction = "asc",
    limit: Limit = 20,
    offset: Offset = 0,
    user=Depends(identity),
):
    if user["role"] == "client":
        client_id = user["client_id"]
    with database(user) as connection:
        return connection.execute(
            f"""SELECT x.*, p.title AS product_title, a.account_number
                FROM v_application x JOIN loan_product p ON p.product_id=x.product_id
                JOIN account a ON a.account_id = x.account_id
                WHERE (%s::int IS NULL OR x.client_id=%s)
                AND (%s::text IS NULL OR x.status=%s)
                AND (%s::int IS NULL OR x.product_id=%s)
                ORDER BY x.{sort} {direction}, x.application_id LIMIT %s OFFSET %s""",
            (
                client_id,
                client_id,
                status,
                status,
                product_id,
                product_id,
                limit,
                offset,
            ),
        ).fetchall()


@app.post("/applications", status_code=201, tags=["Заявки"])
def add_application(data: ApplicationCreate, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    check_client(user, data.client_id)
    with database(user) as connection:
        check_object(connection, user, "account", "account_id", data.account_id)
        return connection.execute(
            "SELECT submit_application(%s,%s,%s,%s,%s,CURRENT_DATE) AS application_id",
            (
                data.client_id,
                data.product_id,
                data.account_id,
                data.amount,
                data.term_months,
            ),
        ).fetchone()


@app.get("/applications/{application_id}", tags=["Заявки"])
def application(application_id: int, user=Depends(identity)):
    with database(user) as connection:
        return check_object(
            connection, user, "v_application", "application_id", application_id
        )


CONTRACTS_TODAY = """
    WITH paid AS (
        SELECT schedule_id, SUM(amount) AS amount
        FROM payment WHERE paid_at <= CURRENT_DATE GROUP BY schedule_id
    ), overdue AS (
        SELECT s.loan_id, SUM(s.amount_due - COALESCE(p.amount, 0)) AS past_due
        FROM payment_schedule s LEFT JOIN paid p USING (schedule_id)
        WHERE s.due_date < CURRENT_DATE AND s.amount_due > COALESCE(p.amount, 0)
        GROUP BY s.loan_id
    )
    SELECT r.loan_id, r.client_id, r.employee_id, r.product_id, r.client_name,
           r.employee_name, r.title, r.amount,
           CASE WHEN r.status = 'closed' THEN 'closed'
                WHEN o.past_due > 0 THEN 'overdue' ELSE 'active' END AS status,
           r.issue_date, r.remaining,
           CASE WHEN r.status = 'closed' THEN 0 ELSE COALESCE(o.past_due,0) END AS past_due
    FROM report_contracts r LEFT JOIN overdue o USING (loan_id)
    WHERE r.issue_date <= CURRENT_DATE
"""


@app.get("/applications/{application_id}/arrears", tags=["Заявки"])
def application_arrears(application_id: int, user=Depends(identity)):
    with database(user) as connection:
        request = check_object(
            connection, user, "v_application", "application_id", application_id
        )
        rows = connection.execute(
            f"""SELECT loan_id, title, amount, status, past_due
                FROM ({CONTRACTS_TODAY}) AS contracts
                WHERE client_id=%s AND status='overdue'
                ORDER BY loan_id""",
            (request["client_id"],),
        ).fetchall()
        return {
            "on": connection.execute("SELECT CURRENT_DATE AS today").fetchone()["today"],
            "contracts": rows,
        }


@app.patch("/applications/{application_id}", tags=["Заявки"])
def change_application(
    application_id: int, data: ApplicationUpdate, user=Depends(identity)
):
    allowed(user, "client", "manager", "admin")
    with database(user) as connection:
        check_object(
            connection, user, "v_application", "application_id", application_id
        )
        connection.execute(
            "SELECT update_application(%s,%s,%s)",
            (application_id, data.amount, data.term_months),
        )
    return {"updated": True}


@app.delete("/applications/{application_id}", tags=["Заявки"])
def remove_application(application_id: int, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    with database(user) as connection:
        check_object(
            connection, user, "v_application", "application_id", application_id
        )
        connection.execute("SELECT delete_application(%s)", (application_id,))
    return {"deleted": True}


@app.post("/applications/{application_id}/decision", tags=["Бизнес-операции"])
def decision(application_id: int, data: Decision, user=Depends(identity)):
    allowed(user, "manager", "admin")
    if user["role"] == "manager" and user["employee_id"] != data.employee_id:
        raise HTTPException(403, "Нельзя принять решение от имени другого сотрудника")
    if data.approve and data.rate is None:
        raise HTTPException(422, "Укажите ставку для выдачи кредита")
    if not data.approve and not data.reason.strip():
        raise HTTPException(422, "Укажите причину отказа")
    with database(user) as connection:
        if not data.approve:
            connection.execute(
                "SELECT reject_application(%s,%s,%s)",
                (application_id, data.employee_id, data.reason),
            )
            return {"loan_id": None}
        return connection.execute(
            "SELECT decide_application(%s,%s,%s,%s,CURRENT_DATE) AS loan_id",
            (
                application_id,
                data.employee_id,
                data.approve,
                data.rate,
            ),
        ).fetchone()


@app.get("/loans", tags=["Договоры"])
def loans(
    status: LoanStatus | None = None,
    client_id: Annotated[int | None, Query(gt=0, le=2147483647)] = None,
    product_id: Annotated[int | None, Query(gt=0, le=2147483647)] = None,
    sort: Literal["loan_id", "issue_date", "remaining", "amount"] = "loan_id",
    direction: Direction = "asc",
    limit: Limit = 20,
    offset: Offset = 0,
    user=Depends(identity),
):
    if user["role"] == "client":
        client_id = user["client_id"]
    with database(user) as connection:
        return connection.execute(
            f"""SELECT x.*, p.title AS product_title
                FROM v_loan_summary x JOIN loan_product p ON p.product_id=x.product_id

                WHERE (%s::int IS NULL OR x.client_id=%s)
                AND (%s::text IS NULL OR x.status=%s)
                AND (%s::int IS NULL OR x.product_id=%s)
                ORDER BY x.{sort} {direction}, x.loan_id LIMIT %s OFFSET %s""",
            (
                client_id,
                client_id,
                status,
                status,
                product_id,
                product_id,
                limit,
                offset,
            ),
        ).fetchall()


@app.get("/loans/{loan_id}", tags=["Договоры"])
def loan(loan_id: int, user=Depends(identity)):
    with database(user) as connection:
        check_object(connection, user, "v_contract", "loan_id", loan_id)
        return connection.execute(
            "SELECT * FROM v_loan_summary WHERE loan_id=%s", (loan_id,)
        ).fetchone()


@app.get("/loans/{loan_id}/schedule", tags=["Договоры"])
def schedule(loan_id: int, user=Depends(identity)):
    with database(user) as connection:
        check_object(connection, user, "v_contract", "loan_id", loan_id)
        return connection.execute(
            "SELECT * FROM v_schedule_status WHERE loan_id=%s ORDER BY payment_no",
            (loan_id,),
        ).fetchall()


@app.get("/loans/{loan_id}/payments", tags=["Договоры"])
def payments(
    loan_id: int, limit: Limit = 20, offset: Offset = 0, user=Depends(identity)
):
    with database(user) as connection:
        check_object(connection, user, "v_contract", "loan_id", loan_id)
        return connection.execute(
            """SELECT s.payment_no,p.paid_at,p.amount,p.operation_id
            FROM payment p JOIN payment_schedule s USING(schedule_id) WHERE s.loan_id=%s
            ORDER BY p.paid_at DESC,p.operation_id DESC LIMIT %s OFFSET %s""",
            (loan_id, limit, offset),
        ).fetchall()


@app.post("/loans/{loan_id}/payments", tags=["Бизнес-операции"])
def pay(loan_id: int, data: Payment, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    with database(user) as connection:
        check_object(connection, user, "v_contract", "loan_id", loan_id)
        connection.execute(
            "CALL make_payment(%s,%s,CURRENT_DATE)", (loan_id, data.amount)
        )
    return {"paid": True}


@app.post("/loans/{loan_id}/advance", tags=["Бизнес-операции"])
def advance(loan_id: int, data: Payment, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    with database(user) as connection:
        check_object(connection, user, "v_contract", "loan_id", loan_id)
        connection.execute(
            "CALL repay_early(%s,%s,CURRENT_DATE)", (loan_id, data.amount)
        )
    return {"paid": True}


@app.post("/accounts/{account_id}/deposits", tags=["Бизнес-операции"])
def add_deposit(account_id: int, data: Deposit, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    with database(user) as connection:
        check_object(connection, user, "account", "account_id", account_id)
        return connection.execute(
            "SELECT deposit(%s,%s,CURRENT_DATE) AS operation_id",
            (account_id, data.amount),
        ).fetchone()


@app.post("/transfers", tags=["Бизнес-операции"])
def transfer(data: Transfer, user=Depends(identity)):
    allowed(user, "client", "manager", "admin")
    with database(user) as connection:
        check_object(connection, user, "account", "account_id", data.from_account)
        return connection.execute(
            "SELECT transfer(%s,%s,%s,CURRENT_DATE) AS operation_id",
            (data.from_account, data.to_account, data.amount),
        ).fetchone()


@app.post("/maintenance/daily", tags=["Обслуживание"])
def daily(on: date, user=Depends(identity)):
    allowed(user, "admin")
    with database(user) as connection:
        return connection.execute("SELECT run_daily(%s) AS result", (on,)).fetchone()[
            "result"
        ]


@app.post("/reports/refresh", tags=["Отчёты"])
def refresh(user=Depends(identity)):
    allowed(user, "admin")
    with database(user) as connection:
        connection.execute("SELECT refresh_analytics()")
    return {"refreshed": True}


REPORTS = {
    "contracts": ("report_contracts", "loan_id"),
    "clients_without_loans": ("report_clients_without_loans", "client_id"),
    "repeat_borrowers": ("report_repeat_borrowers", "client_id"),
    "unpaid_contracts": ("report_unpaid_contracts", "loan_id"),
    "employee_rank": ("report_employee_rank", "position,employee_id"),
    "payment_running": ("report_payment_running", "client_id,paid_at,operation_id"),
}
ReportName = Literal[
    "contracts",
    "clients_without_loans",
    "repeat_borrowers",
    "unpaid_contracts",
    "portfolio",
    "employee_rank",
    "payment_running",
    "monthly",
]


@app.get("/reports/{report}", tags=["Отчёты"])
def report(
    report: ReportName,
    on: date | None = None,
    limit: Limit = 50,
    offset: Offset = 0,
    user=Depends(identity),
):
    allowed(user, "manager", "admin", "auditor")
    on = on or date.today()
    if report == "contracts":
        query, args = CONTRACTS_TODAY + " ORDER BY loan_id", ()
    elif report == "portfolio":
        query, args = "SELECT * FROM report_portfolio(%s) ORDER BY product_id", (on,)
    elif report == "monthly":
        query, args = (
            "SELECT * FROM report_monthly(%s,%s) ORDER BY month",
            (date(on.year, 1, 1), on),
        )
    else:
        view, order = REPORTS[report]
        query, args = f"SELECT * FROM {view} ORDER BY {order}", ()
    with database(user) as connection:
        return connection.execute(
            query + " LIMIT %s OFFSET %s", args + (limit, offset)
        ).fetchall()


@app.get("/reports/materialized/cashflow", tags=["Отчёты"])
def cashflow(limit: Limit = 50, offset: Offset = 0, user=Depends(identity)):
    allowed(user, "manager", "admin", "auditor")
    with database(user) as connection:
        return connection.execute(
            "SELECT * FROM mv_monthly_cashflow ORDER BY month,product_id LIMIT %s OFFSET %s",
            (limit, offset),
        ).fetchall()


@app.get("/audit", tags=["Аудит"])
def audit(limit: Limit = 50, offset: Offset = 0, user=Depends(identity)):
    allowed(user, "admin", "auditor")
    with database(user) as connection:
        return connection.execute(
            "SELECT * FROM audit_log ORDER BY audit_id DESC LIMIT %s OFFSET %s",
            (limit, offset),
        ).fetchall()
