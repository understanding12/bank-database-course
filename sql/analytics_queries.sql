-- Выполнять после установки схемы. Содержательные запросы определены в 06_reports.sql.
-- Q1 — договоры: клиент, сотрудник, продукт, сумма, задолженность.
SELECT * FROM report_contracts ORDER BY loan_id LIMIT 20;
-- Q2 — клиенты без договоров: LEFT JOIN и NOT EXISTS.
SELECT * FROM report_clients_without_loans ORDER BY client_id LIMIT 20;
-- Q3 — повторные заёмщики: GROUP BY / HAVING.
SELECT * FROM report_repeat_borrowers ORDER BY contracts DESC, client_id LIMIT 20;
-- Q4 — договоры без платежей: NOT EXISTS.
SELECT * FROM report_unpaid_contracts ORDER BY loan_id LIMIT 20;
-- Q5 — портфель и просрочка на контрольную дату (несколько CTE).
SELECT * FROM report_portfolio(DATE '2026-11-15');
-- Q6 — рейтинг менеджеров: RANK.
SELECT * FROM report_employee_rank ORDER BY position, employee_id;
-- Q7 — накопительный итог платежей: SUM OVER.
SELECT * FROM report_payment_running ORDER BY client_id,paid_at,operation_id LIMIT 20;
-- Q8 — динамика по месяцам: CTE, generate_series, LEFT JOIN, LAG.
SELECT * FROM report_monthly(DATE '2026-01-01', DATE '2026-11-15');
-- Материализованное представление и управляемое обновление.
SELECT refresh_analytics();
SELECT * FROM mv_monthly_cashflow ORDER BY month,product_id;
