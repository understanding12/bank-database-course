from psycopg import sql

OPERATIONAL = [
    "loan_application",
    "loan",
    "loan_balance",
    "payment_schedule",
    "payment",
    "bank_operation",
    "ledger_entry",
    "penalty",
]


def validate(c, as_of):
    tables = c.execute(
        "SELECT tablename FROM pg_tables WHERE schemaname='public' ORDER BY tablename"
    ).fetchall()
    counts = {
        r[0]: c.execute(
            sql.SQL("SELECT count(*) FROM {}").format(sql.Identifier(r[0]))
        ).fetchone()[0]
        for r in tables
    }
    checks = {
        "balanced_operations": "SELECT count(*) FROM (SELECT o.operation_id FROM bank_operation o LEFT JOIN ledger_entry e USING(operation_id) GROUP BY o.operation_id HAVING count(e.entry_id)<2 OR coalesce(sum(e.amount_delta),0)<>0) x",
        "account_balances_match_ledger": "SELECT count(*) FROM account a WHERE balance<>coalesce((SELECT sum(amount_delta) FROM ledger_entry WHERE account_id=a.account_id),0)",
        "loan_balances_match_payments": "SELECT count(*) FROM loan_balance b WHERE total_due<>(SELECT sum(amount_due) FROM payment_schedule WHERE loan_id=b.loan_id) OR paid<>coalesce((SELECT sum(p.amount) FROM payment p JOIN payment_schedule s USING(schedule_id) WHERE s.loan_id=b.loan_id),0)",
        "schedule_not_overpaid": "SELECT count(*) FROM v_schedule_status WHERE remaining<0",
        "closed_iff_paid": "SELECT count(*) FROM loan l JOIN loan_balance b USING(loan_id) WHERE (status='closed') IS DISTINCT FROM (paid=total_due)",
        "applications_match_contracts": "SELECT count(*) FROM v_contract l JOIN v_application a USING(application_id) WHERE a.status<>'approved' OR (l.client_id,l.amount,l.term_months,l.account_id,l.product_id,l.employee_id) IS DISTINCT FROM (a.client_id,a.amount,a.term_months,a.account_id,a.product_id,a.decided_by)",
        "schedule_row_count": "SELECT count(*) FROM v_contract l WHERE term_months<>(SELECT count(*) FROM payment_schedule WHERE loan_id=l.loan_id)",
        "no_negative_client_accounts": "SELECT count(*) FROM account WHERE account_type='client' AND balance<0",
    }
    violations = {
        name: c.execute(query).fetchone()[0] for name, query in checks.items()
    }
    return {
        "counts": counts,
        "operational_tables": OPERATIONAL,
        "operational_rows": sum(counts.get(n, 0) for n in OPERATIONAL),
        "as_of": str(as_of),
        "violations": violations,
        "passed": all(v == 0 for v in violations.values()),
    }
