from decimal import Decimal


def test_known_portfolio(c):
    rows = c.execute(
        "SELECT product_id,contracts,principal,remaining FROM report_portfolio('2026-11-15') ORDER BY 1"
    ).fetchall()
    assert rows == [
        (1, 2, Decimal("200000"), Decimal("190200")),
        (2, 1, Decimal("3000000"), Decimal("5162500")),
        (3, 1, Decimal("60000"), Decimal("0")),
    ]


def test_known_employee_rank(c):
    rows = c.execute(
        "SELECT employee_id,contracts,principal,position FROM report_employee_rank ORDER BY employee_id"
    ).fetchall()
    assert rows == [(1, 2, Decimal("180000"), 2), (2, 2, Decimal("3080000"), 1)]


def test_known_payment_running(c):
    rows = c.execute(
        "SELECT amount,running_total FROM report_payment_running WHERE client_id=1 ORDER BY operation_id"
    ).fetchall()
    assert rows == [
        (Decimal("11800"), Decimal("11800")),
        (Decimal("11800"), Decimal("23600")),
        (Decimal("11800"), Decimal("35400")),
    ]


def test_materialized_refresh(c):
    c.execute("SELECT refresh_analytics()")
    assert (
        c.execute("SELECT sum(amount) FROM mv_monthly_cashflow").fetchone()[0]
        == c.execute("SELECT sum(amount) FROM payment").fetchone()[0]
    )


def test_monthly_includes_zero_months(c):
    rows = c.execute(
        "SELECT month,amount,previous_amount FROM report_monthly('2026-01-01','2026-03-01')"
    ).fetchall()
    assert len(rows) == 3
    assert rows[0][1:] == (0, None)
    assert rows[1][1:] == (Decimal("11800"), 0)
