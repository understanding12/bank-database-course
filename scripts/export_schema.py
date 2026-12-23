"""Export the physical ER model directly from PostgreSQL metadata."""

import argparse
from collections import defaultdict
from html import escape
import json
from pathlib import Path
import os

import psycopg
from psycopg.rows import dict_row

ROOT = Path(__file__).resolve().parents[1]


def metadata(dsn):
    with psycopg.connect(dsn, row_factory=dict_row) as connection:
        fields = connection.execute("""SELECT c.relname AS table_name,a.attname AS name,
            format_type(a.atttypid,a.atttypmod) AS type,a.attnotnull AS not_null,
            pg_get_expr(d.adbin,d.adrelid) AS default, a.attidentity AS identity
            FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
            JOIN pg_attribute a ON a.attrelid=c.oid
            LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
            WHERE n.nspname='public' AND c.relkind='r' AND a.attnum>0 AND NOT a.attisdropped
            ORDER BY c.relname,a.attnum""").fetchall()
        constraints = connection.execute("""SELECT t.relname AS table_name,co.conname AS name,
            co.contype AS type, pg_get_constraintdef(co.oid) AS definition,
            ARRAY(SELECT a.attname FROM unnest(co.conkey) WITH ORDINALITY AS k(num,ord)
              JOIN pg_attribute a ON a.attrelid=co.conrelid AND a.attnum=k.num ORDER BY k.ord) AS columns,
            ft.relname AS references_table,
            ARRAY(SELECT a.attname FROM unnest(co.confkey) WITH ORDINALITY AS k(num,ord)
              JOIN pg_attribute a ON a.attrelid=co.confrelid AND a.attnum=k.num ORDER BY k.ord) AS references_columns
            FROM pg_constraint co JOIN pg_class t ON t.oid=co.conrelid
            JOIN pg_namespace n ON n.oid=t.relnamespace LEFT JOIN pg_class ft ON ft.oid=co.confrelid
            WHERE n.nspname='public' AND t.relkind='r' ORDER BY t.relname,co.conname""").fetchall()
    tables = defaultdict(list)
    for field in fields:
        tables[field.pop("table_name")].append(dict(field))
    return {
        "tables": [{"table": name, "columns": cols} for name, cols in tables.items()],
        "constraints": [dict(c) for c in constraints],
    }


def dot(data, compact=False):
    """Use explicit column ports and crow's feet on foreign-key edges."""
    groups = {
        "person": "#e5eef7",
        "client": "#e5eef7",
        "employee": "#e5eef7",
        "app_user": "#ece9f6",
        "app_session": "#ece9f6",
        "loan_product": "#f5eedb",
        "product_rate": "#f5eedb",
        "loan_application": "#e4f1e7",
        "loan": "#e4f1e7",
        "loan_borrower": "#e4f1e7",
        "loan_balance": "#e4f1e7",
        "payment_schedule": "#fff0dd",
        "payment": "#fff0dd",
        "penalty": "#fff0dd",
        "account": "#e3f0ef",
        "bank_operation": "#e3f0ef",
        "ledger_entry": "#e3f0ef",
        "audit_log": "#f0f0f0",
    }
    constraints = defaultdict(list)
    for c in data["constraints"]:
        constraints[c["table_name"]].append(c)
    fields = {
        t["table"]: {col["name"]: col for col in t["columns"]} for t in data["tables"]
    }
    lines = [
        "digraph G {",
        'graph [rankdir=LR, bgcolor="white", pad=0.25, nodesep=0.40, ranksep=0.65, splines=polyline, fontname="DejaVu Sans", labelloc=t, fontsize=18, label="Физическая модель банковской системы\\nPK — первичный ключ | FK — внешний ключ | UQ — уникальный ключ | NN — NOT NULL"];',
        'node [shape=plain, fontname="DejaVu Sans", fontsize=10];',
        'edge [color="#54656b", arrowsize=0.63, penwidth=0.9, dir=both];',
    ]
    for t in data["tables"]:
        name = t["table"]
        cols = t["columns"]
        rows = []
        rows.append(
            f'<TR><TD COLSPAN="3" BGCOLOR="{groups[name]}"><B>{name}</B></TD></TR>'
        )
        if not compact:
            for col in cols:
                markers = []
                for key, marker in [("p", "PK"), ("f", "FK"), ("u", "UQ")]:
                    if any(
                        c["type"] == key
                        and col["name"] in c["columns"]
                        and (key != "u" or len(c["columns"]) == 1)
                        for c in constraints[name]
                    ):
                        markers.append(marker)
                if col["not_null"]:
                    markers.append("NN")
                typ = (
                    col["type"]
                    .replace("character varying", "varchar")
                    .replace("timestamp with time zone", "timestamptz")
                    .replace("character(", "char(")
                )
                marker = " ".join(markers) or "—"
                rows.append(
                    f'<TR><TD PORT="{escape(col["name"])}_in" ALIGN="LEFT">{escape(col["name"])}</TD><TD ALIGN="LEFT">{escape(typ)}</TD><TD PORT="{escape(col["name"])}_out" ALIGN="LEFT">{marker}</TD></TR>'
                )
            for c in constraints[name]:
                if c["type"] in ("p", "u") and len(c["columns"]) > 1:
                    mark = "PK" if c["type"] == "p" else "UQ"
                    rows.append(
                        f'<TR><TD COLSPAN="3" ALIGN="LEFT"><FONT POINT-SIZE="9">{mark} ({escape(", ".join(c["columns"]))})</FONT></TD></TR>'
                    )
        else:
            pass
        lines.append(
            f'{name} [label=<<TABLE BORDER="1" CELLBORDER="1" CELLSPACING="0" CELLPADDING="4" COLOR="#9babb0">'
            + "".join(rows)
            + "</TABLE>>];"
        )
    for c in data["constraints"]:
        if c["type"] != "f":
            continue
        child = c["table_name"]
        parent = c["references_table"]
        cols = c["columns"]
        refs = c["references_columns"]
        unique = any(
            k["type"] in ("p", "u") and set(k["columns"]) == set(cols)
            for k in constraints[child]
        )
        optional = not all(fields[child][col]["not_null"] for col in cols)
        tail = "odottee" if optional else "teetee"
        head = "odottee" if unique else "odotcrow"
        source = parent if compact else f"{parent}:{refs[0]}_out:e"
        target = child if compact else f"{child}:{cols[0]}_in:w"
        lines.append(f"{source} -> {target} [arrowtail={tail},arrowhead={head}];")
    if compact:
        lines[1] = (
            'graph [rankdir=LR, bgcolor="white", pad=0.15, nodesep=0.25, ranksep=0.34, splines=polyline, fontname="DejaVu Sans", labelloc=t, fontsize=11, label="Связи таблиц. Круг — необязательная связь, черта — одна запись, вилка — множество"];'
        )
        lines[2] = 'node [shape=plain, fontname="DejaVu Sans", fontsize=12];'
    lines.append("}")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--dsn", default=os.getenv("ADMIN_DATABASE_URL"))
    parser.add_argument("--out", type=Path, default=ROOT / "docs")
    args = parser.parse_args()
    if not args.dsn:
        parser.error("Укажите ADMIN_DATABASE_URL")
    data = metadata(args.dsn)
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "data_dictionary.json").write_text(
        json.dumps(data, ensure_ascii=False, indent=2)
    )
    (args.out / "er_physical.dot").write_text(dot(data))
    (args.out / "er_overview.dot").write_text(dot(data, compact=True))
    print(
        len(data["tables"]),
        "tables;",
        sum(c["type"] == "f" for c in data["constraints"]),
        "foreign keys",
    )
