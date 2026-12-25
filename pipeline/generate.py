"""Детерминированный рецепт: записи CSV + seed + дата + контрольные суммы."""

import argparse
import csv
from datetime import date, timedelta
from decimal import Decimal
import hashlib
import json
from pathlib import Path
import random

PROFILES = {"control": (8, 9), "demo": (80, 90), "performance": (650, 1800)}


def generate(
    out: Path, profile="demo", seed=20261115, as_of=date(2026, 11, 15), vocab_path=None
):
    rng = random.Random(seed)
    out.mkdir(parents=True, exist_ok=True)
    names = [
        "Тестов Иван Петрович",
        "Примерова Анна Сергеевна",
        "Модельный Олег Викторович",
        "Учебная Мария Андреевна",
    ]
    vocab_sha = None
    if vocab_path:
        cache = Path(vocab_path)
        data = json.loads(cache.read_text())
        names = data["vocabulary"]["names"]
        vocab_sha = hashlib.sha256(cache.read_bytes()).hexdigest()
    people_n, loans_n = PROFILES[profile]
    with (out / "clients.csv").open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(
            [
                "external_id",
                "last_name",
                "first_name",
                "middle_name",
                "passport",
                "phone",
                "birth_date",
                "registered_at",
            ]
        )
        for i in range(1, people_n + 1):
            parts = rng.choice(names).split(maxsplit=2)
            if len(parts) < 2:
                raise ValueError("В словаре нужны фамилия и имя")
            w.writerow(
                [
                    i,
                    parts[0],
                    parts[1],
                    parts[2] if len(parts) == 3 else "",
                    f"SYN{seed % 100000:05d}{i:07d}",
                    f"+7009{i:07d}",
                    date(1965 + i % 35, 1 + i % 12, 1 + i % 27),
                    "2020-01-01",
                ]
            )
    with (out / "loans.csv").open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(
            [
                "external_client",
                "product_type",
                "amount",
                "rate",
                "term_months",
                "issued_on",
                "scenario",
            ]
        )
        for i in range(loans_n):
            kind = ["consumer", "mortgage", "installment"][i % 3]
            terms = {
                "consumer": [6, 12, 24, 36, 60, 120],
                "mortgage": [60, 120, 180, 240, 300],
                "installment": [6],
            }[kind]
            term = rng.choice(terms)
            amount = Decimal(rng.randint(30, 3000) * 1000)
            issued = as_of - timedelta(days=rng.randint(20, 1500))
            scenario = (
                "closed"
                if kind == "installment" and i % 5 == 0
                else "overdue"
                if i % 4 == 0
                else "partial"
                if i % 3 == 0
                else "regular"
            )
            w.writerow(
                [
                    1 + i % people_n,
                    kind,
                    str(amount),
                    {"consumer": "18.50", "mortgage": "10.00", "installment": "0.00"}[
                        kind
                    ],
                    term,
                    issued.isoformat(),
                    scenario,
                ]
            )
    files = {
        p.name: hashlib.sha256(p.read_bytes()).hexdigest()
        for p in [out / "clients.csv", out / "loans.csv"]
    }
    manifest = {
        "schema_version": 2,
        "profile": profile,
        "seed": seed,
        "as_of": as_of.isoformat(),
        "clients": people_n,
        "loans": loans_n,
        "vocabulary_sha256": vocab_sha,
        "files": files,
        "semantics": "load once into a fresh database; refuses existing SYN passports",
        "money_model": "simple contractual interest, final schedule item corrects rounding",
    }
    (out / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2)
    )
    return manifest


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--profile", choices=PROFILES, default="demo")
    p.add_argument("--seed", type=int, default=20261115)
    p.add_argument("--as-of", type=date.fromisoformat, default=date(2026, 11, 15))
    p.add_argument("--vocabulary", type=Path)
    a = p.parse_args()
    print(
        json.dumps(
            generate(a.output, a.profile, a.seed, a.as_of, a.vocabulary),
            ensure_ascii=False,
        )
    )
