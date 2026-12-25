"""Password verification and database-backed opaque sessions."""

from datetime import date, datetime, timedelta, timezone
import hashlib
import secrets
from typing import Annotated
from pydantic import model_validator

from fastapi import APIRouter, Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, ConfigDict, StringConstraints

from app.db import database

router = APIRouter(prefix="/auth", tags=["Авторизация"])
bearer = HTTPBearer(auto_error=False)
ITERATIONS = 600_000
Email = Annotated[
    str,
    StringConstraints(
        strip_whitespace=True,
        to_lower=True,
        max_length=254,
        pattern=r"^[^\s@]+@[^\s@]+\.[^\s@]+$",
    ),
]
Password = Annotated[str, StringConstraints(min_length=8, max_length=128)]


class Login(BaseModel):
    model_config = ConfigDict(extra="forbid")
    email: Email
    password: Password


NamePart = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=150)]


class PersonName(BaseModel):
    last_name: NamePart
    first_name: NamePart
    middle_name: NamePart | None = None

    @model_validator(mode="before")
    @classmethod
    def read_previous_form(cls, values):
        if not isinstance(values, dict):
            return values
        values = values.copy()
        if "full_name" in values and not any(k in values for k in ("last_name", "first_name", "middle_name")):
            legacy = values.pop("full_name")
            if not isinstance(legacy, str) or len(legacy.split()) < 2:
                raise ValueError("Укажите фамилию и имя")
            parts = legacy.split(maxsplit=2)
            values.update(last_name=parts[0], first_name=parts[1], middle_name=parts[2] if len(parts)==3 else None)
        if isinstance(values.get("middle_name"), str) and not values["middle_name"].strip():
            values["middle_name"] = None
        return values


class Register(Login, PersonName):
    passport: Annotated[
        str, StringConstraints(strip_whitespace=True, min_length=3, max_length=20)
    ]
    phone: Annotated[str, StringConstraints(pattern=r"^(\+7|8)[0-9]{10}$")]
    birth_date: date


def hash_password(password):
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, ITERATIONS)
    return f"pbkdf2_sha256${ITERATIONS}${salt.hex()}${digest.hex()}"


def verify_password(password, encoded):
    try:
        algorithm, rounds, salt, digest = encoded.split("$")
        if algorithm != "pbkdf2_sha256" or int(rounds) != ITERATIONS:
            return False
        actual = hashlib.pbkdf2_hmac(
            "sha256", password.encode(), bytes.fromhex(salt), int(rounds)
        )
        return secrets.compare_digest(actual, bytes.fromhex(digest))
    except (ValueError, TypeError):
        return False


# Perform the same password derivation when the email is unknown.
DUMMY_HASH = f"pbkdf2_sha256${ITERATIONS}${'00' * 16}${'00' * 32}"


def token_digest(token):
    return hashlib.sha256(token.encode()).hexdigest()


def identity(credentials: HTTPAuthorizationCredentials | None = Depends(bearer)):
    if credentials is None:
        raise HTTPException(401, "Войдите в систему")
    with database() as connection:
        user = connection.execute(
            "SELECT * FROM auth_session_user(%s)",
            (token_digest(credentials.credentials),),
        ).fetchone()
    if user is None:
        raise HTTPException(401, "Сессия истекла или недействительна")
    return user


@router.post("/register", status_code=201)
def register(data: Register):
    with database() as connection:
        user = connection.execute(
            "SELECT auth_register(%s,%s,%s,%s,%s,%s,%s,%s) AS user_id",
            (
                data.email,
                hash_password(data.password),
                data.last_name,
                data.first_name,
                data.middle_name,
                data.passport,
                data.phone,
                data.birth_date,
            ),
        ).fetchone()
    return user


@router.post("/login")
def login(data: Login):
    with database() as connection:
        user = connection.execute(
            "SELECT * FROM auth_credentials(%s)", (data.email,)
        ).fetchone()
        valid = verify_password(
            data.password, user["password_hash"] if user else DUMMY_HASH
        )
        if not valid or user is None:
            raise HTTPException(401, "Неверная почта или пароль")
        token = secrets.token_urlsafe(32)
        expires = datetime.now(timezone.utc) + timedelta(hours=12)
        connection.execute(
            "SELECT auth_session_create(%s,%s,%s)",
            (user["user_id"], token_digest(token), expires),
        )
    user.pop("password_hash")
    return {"token": token, "token_type": "bearer", "expires_at": expires, "user": user}


@router.get("/me")
def me(user=Depends(identity)):
    return user


@router.post("/logout")
def logout(
    credentials: HTTPAuthorizationCredentials = Depends(bearer), user=Depends(identity)
):
    with database(user) as connection:
        connection.execute(
            "SELECT auth_session_revoke(%s)", (token_digest(credentials.credentials),)
        )
    return {"logged_out": True}
