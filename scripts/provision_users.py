"""Provision accounts for the demo using the owner connection and a local secret."""

import os
import sys
from pathlib import Path

import psycopg

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.auth import hash_password


def provision_users(dsn, password):
    if len(password) < 8:
        raise ValueError("Демонстрационный пароль должен содержать минимум 8 символов")
    users = [
        ("client@bank.test", "client", 1, None),
        ("manager@bank.test", "manager", None, 1),
        ("admin@bank.test", "admin", None, None),
        ("auditor@bank.test", "auditor", None, None),
    ]
    with psycopg.connect(dsn) as connection:
        for email, role, client_id, employee_id in users:
            if not connection.execute(
                "SELECT 1 FROM app_user WHERE email=%s", (email,)
            ).fetchone():
                connection.execute(
                    """INSERT INTO app_user(email,password_hash,role,client_id,employee_id)
                    VALUES(%s,%s,%s,%s,%s)""",
                    (email, hash_password(password), role, client_id, employee_id),
                )


if __name__ == "__main__":
    provision_users(os.environ["ADMIN_DATABASE_URL"], os.environ["DEMO_PASSWORD"])
    print("Демонстрационные учётные записи созданы.")
