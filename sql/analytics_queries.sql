SELECT * FROM report_contracts ORDER BY loan_id LIMIT 20;

SELECT * FROM report_clients_without_loans ORDER BY client_id LIMIT 20;

SELECT * FROM report_repeat_borrowers ORDER BY contracts DESC, client_id LIMIT 20;

SELECT * FROM report_unpaid_contracts ORDER BY loan_id LIMIT 20;

SELECT * FROM report_portfolio(DATE '2026-11-15');

SELECT * FROM report_employee_rank ORDER BY position, employee_id;

SELECT * FROM report_payment_running ORDER BY client_id,paid_at,operation_id LIMIT 20;

SELECT * FROM report_monthly(DATE '2026-01-01', DATE '2026-11-15');

SELECT refresh_analytics();
SELECT * FROM mv_monthly_cashflow ORDER BY month,product_id;
