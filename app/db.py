"""One connection and transaction per operation, using the restricted runtime role."""

from contextlib import contextmanager
import os

import psycopg
from fastapi import HTTPException
from psycopg.rows import dict_row


@contextmanager
def database(user=None):
    dsn = os.environ.get("DATABASE_URL")
    if not dsn:
        raise HTTPException(503, "Не настроено подключение к БД")
    with psycopg.connect(dsn, row_factory=dict_row) as connection:
        if user:
            actor_id = (
                user.get("client_id") or user.get("employee_id") or user["user_id"]
            )
            connection.execute(
                "SELECT set_config('app.actor', %s, true)",
                (f"{user['role']}:{actor_id}",),
            )
        yield connection


def allowed(user, *roles):
    if user["role"] not in roles:
        raise HTTPException(403, "Недостаточно прав")


def check_client(user, client_id):
    if user["role"] == "client" and user["client_id"] != client_id:
        raise HTTPException(403, "Данные другого клиента недоступны")


def check_object(connection, user, table, key, value):
    # Table and key come only from fixed route definitions.
    query = psycopg.sql.SQL("SELECT * FROM {} WHERE {}=%s").format(
        psycopg.sql.Identifier(table), psycopg.sql.Identifier(key)
    )
    row = connection.execute(query, (value,)).fetchone()
    if row is None:
        raise HTTPException(404, "Объект не найден")
    check_client(user, row.get("client_id"))
    return row
