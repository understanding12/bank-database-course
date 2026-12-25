"""Create local Compose settings once, with random credentials."""

from pathlib import Path
import secrets

out = Path(__file__).resolve().parents[1] / ".env"
if out.exists():
    raise SystemExit(".env уже есть; он не изменён")
owner_password = secrets.token_urlsafe(24)
app_password = secrets.token_urlsafe(24)
demo_password = secrets.token_urlsafe(16)
out.write_text(
    f"POSTGRES_USER=bank_owner\nPOSTGRES_PASSWORD={owner_password}\nPOSTGRES_DB=bank_course\n"
    f"APP_DB_PASSWORD={app_password}\nDEMO_PASSWORD={demo_password}\n"
    f"ADMIN_DATABASE_URL=postgresql://bank_owner:{owner_password}@db:5432/bank_course\n"
    f"DATABASE_URL=postgresql://bank_app:{app_password}@db:5432/bank_course\n"
)
out.chmod(0o600)
print("Создан .env. Пароль демонстрационных аккаунтов указан в DEMO_PASSWORD.")
