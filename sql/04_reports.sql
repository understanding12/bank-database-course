CREATE OR REPLACE VIEW v_application AS
 SELECT a.application_id,
    a.product_id,
    a.account_id,
    a.amount,
    a.term_months,
    a.status,
    a.created_at,
    a.decided_at,
    a.decided_by,
    a.rejection_reason,
    c.client_id
   FROM (loan_application a
     JOIN account c USING (account_id));

CREATE OR REPLACE VIEW v_contract AS
 SELECT l.loan_id,
    l.application_id,
    l.issue_date,
    l.rate,
    l.status,
    a.client_id,
    a.decided_by AS employee_id,
    a.product_id,
    a.account_id,
    a.amount,
    a.term_months
   FROM (loan l
     JOIN v_application a USING (application_id));

CREATE OR REPLACE VIEW v_person AS
 SELECT person_id,
    passport,
    phone,
    birth_date,
    last_name,
    first_name,
    middle_name,
    concat_ws(' '::text, last_name, first_name, middle_name) AS full_name
   FROM person p;

CREATE OR REPLACE VIEW v_schedule_status AS
 SELECT s.schedule_id,
    s.loan_id,
    s.payment_no,
    s.due_date,
    s.amount_due,
    COALESCE(sum(p.amount), (0)::numeric) AS paid,
    (s.amount_due - COALESCE(sum(p.amount), (0)::numeric)) AS remaining
   FROM (payment_schedule s
     LEFT JOIN payment p ON ((p.schedule_id = s.schedule_id)))
  GROUP BY s.schedule_id;

CREATE OR REPLACE VIEW v_loan_summary AS
 SELECT l.loan_id,
    l.client_id,
    l.employee_id,
    l.product_id,
    l.account_id,
    l.issue_date,
    l.status,
    l.amount,
    b.total_due,
    b.paid,
    (b.total_due - b.paid) AS remaining,
    count(s.schedule_id) FILTER (WHERE (s.remaining > (0)::numeric)) AS unpaid_items
   FROM ((v_contract l
     JOIN loan_balance b USING (loan_id))
     LEFT JOIN v_schedule_status s USING (loan_id))
  GROUP BY l.loan_id, l.client_id, l.employee_id, l.product_id, l.account_id, l.issue_date, l.status, l.amount, b.loan_id;

CREATE MATERIALIZED VIEW mv_monthly_cashflow AS
 SELECT (date_trunc('month'::text, (p.paid_at)::timestamp with time zone))::date AS month,
    l.product_id,
    count(*) AS payment_count,
    sum(p.amount) AS amount
   FROM ((payment p
     JOIN payment_schedule s USING (schedule_id))
     JOIN v_contract l USING (loan_id))
  GROUP BY ((date_trunc('month'::text, (p.paid_at)::timestamp with time zone))::date), l.product_id
  WITH NO DATA;

CREATE UNIQUE INDEX mv_monthly_cashflow_pk ON mv_monthly_cashflow USING btree (month, product_id);

CREATE VIEW report_clients_without_loans AS
 SELECT c.client_id,
    p.full_name,
    count(a.account_id) AS account_count
   FROM ((client c
     JOIN v_person p USING (person_id))
     LEFT JOIN account a USING (client_id))
  WHERE (NOT (EXISTS ( SELECT 1
           FROM v_contract l
          WHERE (l.client_id = c.client_id))))
  GROUP BY c.client_id, p.full_name;

CREATE VIEW report_contracts AS
 SELECT l.loan_id,
    l.client_id,
    l.employee_id,
    l.product_id,
    p.full_name AS client_name,
    ep.full_name AS employee_name,
    pr.title,
    l.amount,
    l.status,
    l.issue_date,
    (b.total_due - b.paid) AS remaining
   FROM ((((((v_contract l
     JOIN client c USING (client_id))
     JOIN v_person p USING (person_id))
     JOIN employee e ON ((e.employee_id = l.employee_id)))
     JOIN v_person ep ON ((ep.person_id = e.person_id)))
     JOIN loan_product pr ON ((pr.product_id = l.product_id)))
     JOIN loan_balance b ON ((b.loan_id = l.loan_id)));

CREATE VIEW report_employee_rank AS
 SELECT employee_id,
    count(*) AS contracts,
    sum(amount) AS principal,
    rank() OVER (ORDER BY (sum(amount)) DESC) AS "position"
   FROM v_contract
  GROUP BY employee_id;

CREATE VIEW report_payment_running AS
 SELECT l.client_id,
    p.operation_id,
    p.paid_at,
    p.amount,
    sum(p.amount) OVER (PARTITION BY l.client_id ORDER BY p.paid_at, p.operation_id ROWS UNBOUNDED PRECEDING) AS running_total
   FROM ((payment p
     JOIN payment_schedule s USING (schedule_id))
     JOIN v_contract l USING (loan_id));

CREATE VIEW report_repeat_borrowers AS
 SELECT client_id,
    count(*) AS contracts,
    sum(amount) AS principal
   FROM v_contract
  GROUP BY client_id
 HAVING (count(*) >= 2);

CREATE VIEW report_unpaid_contracts AS
 SELECT loan_id,
    amount,
    client_id
   FROM v_contract l
  WHERE (NOT (EXISTS ( SELECT 1
           FROM (payment p
             JOIN payment_schedule s USING (schedule_id))
          WHERE (s.loan_id = l.loan_id))));

CREATE OR REPLACE FUNCTION refresh_analytics() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN REFRESH MATERIALIZED VIEW mv_monthly_cashflow; END $$;

CREATE OR REPLACE FUNCTION report_monthly(p_from date, p_to date) RETURNS TABLE(month date, amount numeric, previous_amount numeric, change_amount numeric)
    LANGUAGE sql STABLE
    AS $$
 WITH months AS (SELECT generate_series(date_trunc('month',p_from),date_trunc('month',p_to),interval '1 month')::date AS month),
 totals AS (SELECT date_trunc('month',paid_at)::date AS month,SUM(amount) amount FROM payment
 WHERE paid_at>=date_trunc('month',p_from)::date AND paid_at<(date_trunc('month',p_to)+interval '1 month')::date GROUP BY 1),
 series AS (SELECT m.month,COALESCE(t.amount,0) amount FROM months m LEFT JOIN totals t USING(month)),
 compared AS (SELECT *,LAG(amount) OVER(ORDER BY month) previous_amount FROM series)
 SELECT month,amount,previous_amount,amount-previous_amount FROM compared ORDER BY month;
$$;

CREATE OR REPLACE FUNCTION report_portfolio(p_as_of date) RETURNS TABLE(product_id integer, title character varying, contracts bigint, principal numeric, remaining numeric, overdue_contracts bigint, overdue_share numeric)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
 WITH paid_items AS (
 SELECT schedule_id,SUM(amount) AS paid FROM payment WHERE paid_at<=p_as_of GROUP BY schedule_id
 ), balances AS (
 SELECT l.loan_id,l.product_id,l.amount,SUM(s.amount_due-COALESCE(p.paid,0)) AS remaining,
 BOOL_OR(s.due_date<p_as_of AND s.amount_due>COALESCE(p.paid,0)) AS late
 FROM v_contract l JOIN payment_schedule s USING(loan_id) LEFT JOIN paid_items p USING(schedule_id)
 WHERE l.issue_date<=p_as_of GROUP BY l.loan_id,l.product_id,l.amount
 ), totals AS (
 SELECT product_id,COUNT(*) AS n,SUM(amount) principal,SUM(remaining) remaining,
 COUNT(*) FILTER(WHERE late) AS overdue FROM balances GROUP BY product_id)
 SELECT p.product_id,p.title,COALESCE(t.n,0),COALESCE(t.principal,0),COALESCE(t.remaining,0),
 COALESCE(t.overdue,0),ROUND(COALESCE(t.overdue::numeric/NULLIF(t.n,0),0),4)
 FROM loan_product p LEFT JOIN totals t USING(product_id) ORDER BY p.product_id;
$$;
