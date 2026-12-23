CREATE OR REPLACE VIEW v_loan_summary AS
SELECT l.loan_id,l.client_id,l.employee_id,l.product_id,l.account_id,l.issue_date,l.status,
       l.amount,b.total_due,b.paid,b.total_due-b.paid AS remaining,
       COUNT(s.schedule_id) FILTER(WHERE s.remaining>0) AS unpaid_items
FROM loan l JOIN loan_balance b USING(loan_id)
LEFT JOIN v_schedule_status s USING(loan_id) GROUP BY l.loan_id,b.loan_id;

CREATE MATERIALIZED VIEW mv_monthly_cashflow AS
SELECT date_trunc('month',p.paid_at)::date AS month,l.product_id,
       COUNT(*) AS payment_count,SUM(p.amount) AS amount
FROM payment p JOIN payment_schedule s USING(schedule_id) JOIN loan l USING(loan_id)
GROUP BY 1,2;
CREATE UNIQUE INDEX mv_monthly_cashflow_pk ON mv_monthly_cashflow(month,product_id);
CREATE FUNCTION refresh_analytics() RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN REFRESH MATERIALIZED VIEW mv_monthly_cashflow; END $$;

-- Q1 JOIN: карточки действующих договоров с клиентом, менеджером и продуктом.
CREATE VIEW report_contracts AS
SELECT l.loan_id,l.client_id,l.employee_id,l.product_id,p.full_name AS client_name,
       ep.full_name AS employee_name,pr.title,l.amount,l.status,l.issue_date,b.total_due-b.paid AS remaining
FROM loan l JOIN client c USING(client_id) JOIN person p USING(person_id)
JOIN employee e ON e.employee_id=l.employee_id JOIN person ep ON ep.person_id=e.person_id
JOIN loan_product pr ON pr.product_id=l.product_id JOIN loan_balance b ON b.loan_id=l.loan_id;

-- Q2 LEFT JOIN, NOT EXISTS: клиенты, которые пока не оформили договор.
CREATE VIEW report_clients_without_loans AS
SELECT c.client_id,p.full_name,COUNT(a.account_id) AS account_count
FROM client c JOIN person p USING(person_id) LEFT JOIN account a USING(client_id)
WHERE NOT EXISTS(SELECT 1 FROM loan l WHERE l.client_id=c.client_id)
GROUP BY c.client_id,p.full_name;

-- Q3 GROUP BY/HAVING: повторные заёмщики.
CREATE VIEW report_repeat_borrowers AS
SELECT client_id,COUNT(*) AS contracts,SUM(amount) AS principal
FROM loan GROUP BY client_id HAVING COUNT(*)>=2;

-- Q4 EXISTS: договоры, по которым ещё не было платежей.
CREATE VIEW report_unpaid_contracts AS
SELECT l.loan_id,l.amount,l.client_id FROM loan l
WHERE NOT EXISTS(SELECT 1 FROM payment p JOIN payment_schedule s USING(schedule_id) WHERE s.loan_id=l.loan_id);

-- Q5 сложный отчёт: этапы платежей, остатка, просрочки и долей по продуктам.
CREATE FUNCTION report_portfolio(p_as_of DATE) RETURNS TABLE(
 product_id INT,title VARCHAR,contracts BIGINT,principal NUMERIC,remaining NUMERIC,
 overdue_contracts BIGINT,overdue_share NUMERIC)
LANGUAGE sql STABLE AS $$
 WITH paid_items AS (
 SELECT schedule_id,SUM(amount) AS paid FROM payment WHERE paid_at<=p_as_of GROUP BY schedule_id
 ), balances AS (
 SELECT l.loan_id,l.product_id,l.amount,SUM(s.amount_due-COALESCE(p.paid,0)) AS remaining,
 BOOL_OR(s.due_date<p_as_of AND s.amount_due>COALESCE(p.paid,0)) AS late
 FROM loan l JOIN payment_schedule s USING(loan_id) LEFT JOIN paid_items p USING(schedule_id)
 WHERE l.issue_date<=p_as_of GROUP BY l.loan_id
 ), totals AS (
 SELECT product_id,COUNT(*) AS n,SUM(amount) principal,SUM(remaining) remaining,
 COUNT(*) FILTER(WHERE late) AS overdue FROM balances GROUP BY product_id)
 SELECT p.product_id,p.title,COALESCE(t.n,0),COALESCE(t.principal,0),COALESCE(t.remaining,0),
 COALESCE(t.overdue,0),ROUND(COALESCE(t.overdue::numeric/NULLIF(t.n,0),0),4)
 FROM loan_product p LEFT JOIN totals t USING(product_id) ORDER BY p.product_id;
$$;

-- Q6 RANK: рейтинг менеджеров. Группировка предшествует ранжированию.
CREATE VIEW report_employee_rank AS
SELECT employee_id,COUNT(*) AS contracts,SUM(amount) AS principal,
       RANK() OVER(ORDER BY SUM(amount) DESC) AS position
FROM loan GROUP BY employee_id;

-- Q7 SUM OVER: нарастающий итог платежей клиента в определённом порядке.
CREATE VIEW report_payment_running AS
SELECT l.client_id,p.payment_id,p.paid_at,p.amount,
 SUM(p.amount) OVER(PARTITION BY l.client_id ORDER BY p.paid_at,p.payment_id ROWS UNBOUNDED PRECEDING) AS running_total
FROM payment p JOIN payment_schedule s USING(schedule_id) JOIN loan l USING(loan_id);

-- Q8 сложный отчёт: непрерывные месяцы, LAG и динамика денежных поступлений.
CREATE FUNCTION report_monthly(p_from DATE,p_to DATE) RETURNS TABLE(
 month DATE,amount NUMERIC,previous_amount NUMERIC,change_amount NUMERIC)
LANGUAGE sql STABLE AS $$
 WITH months AS (SELECT generate_series(date_trunc('month',p_from),date_trunc('month',p_to),interval '1 month')::date AS month),
 totals AS (SELECT date_trunc('month',paid_at)::date AS month,SUM(amount) amount FROM payment
 WHERE paid_at>=date_trunc('month',p_from)::date AND paid_at<(date_trunc('month',p_to)+interval '1 month')::date GROUP BY 1),
 series AS (SELECT m.month,COALESCE(t.amount,0) amount FROM months m LEFT JOIN totals t USING(month)),
 compared AS (SELECT *,LAG(amount) OVER(ORDER BY month) previous_amount FROM series)
 SELECT month,amount,previous_amount,amount-previous_amount FROM compared ORDER BY month;
$$;
