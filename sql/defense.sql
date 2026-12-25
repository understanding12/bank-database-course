BEGIN READ ONLY;
SHOW transaction_isolation;

SELECT l.loan_id, a.application_id, c.client_id, a.account_id,
       pr.title, a.amount, a.term_months, l.rate, l.status
FROM loan l
JOIN loan_application a USING (application_id)
JOIN account c USING (account_id)
JOIN loan_product pr USING (product_id)
WHERE l.loan_id = (SELECT max(loan_id) FROM loan);

SELECT s.loan_id, s.payment_no, s.due_date, s.amount_due,
       s.paid, s.remaining, b.total_due - b.paid AS contract_remaining
FROM v_schedule_status s JOIN loan_balance b USING (loan_id)
WHERE s.loan_id = (SELECT max(loan_id) FROM loan)
ORDER BY s.payment_no LIMIT 3;

SELECT s.loan_id, s.payment_no, p.operation_id, p.amount, e.account_id, e.amount_delta
FROM payment_schedule s JOIN payment p USING (schedule_id)
JOIN ledger_entry e USING (operation_id)
WHERE s.loan_id = (SELECT max(loan_id) FROM loan)
ORDER BY p.operation_id,e.entry_id LIMIT 10;

SELECT p.title, count(a.application_id) AS new_applications
FROM loan_product p
LEFT JOIN loan_application a ON a.product_id = p.product_id AND a.status = 'new'
GROUP BY p.product_id, p.title
ORDER BY new_applications DESC, p.product_id;

SELECT a.application_id, a.status, p.title, a.amount, a.rejection_reason
FROM loan_application a
JOIN loan_product p USING (product_id)
LEFT JOIN loan l USING (application_id)
WHERE l.loan_id IS NULL
ORDER BY a.application_id DESC LIMIT 10;

SELECT s.loan_id, s.payment_no, s.due_date, s.amount_due,
       coalesce(sum(p.amount), 0) AS paid,
       s.amount_due - coalesce(sum(p.amount), 0) AS remaining
FROM payment_schedule s
LEFT JOIN payment p USING (schedule_id)
WHERE s.loan_id = (SELECT max(loan_id) FROM loan)
GROUP BY s.schedule_id
ORDER BY s.payment_no LIMIT 12;

SELECT client_id, count(*) AS contracts, sum(amount) AS issued
FROM v_contract
GROUP BY client_id
HAVING count(*) >= 2
ORDER BY contracts DESC, client_id LIMIT 10;

SELECT client_id, loan_id, issue_date, amount,
       sum(amount) OVER (PARTITION BY client_id ORDER BY issue_date, loan_id
                         ROWS UNBOUNDED PRECEDING) AS issued_so_far
FROM v_contract
ORDER BY client_id, issue_date, loan_id LIMIT 10;

SELECT o.operation_id, count(e.entry_id) AS entries, sum(e.amount_delta) AS net
FROM bank_operation o
LEFT JOIN ledger_entry e USING (operation_id)
GROUP BY o.operation_id
HAVING count(e.entry_id) < 2 OR sum(e.amount_delta) <> 0;

SELECT indexname, indexdef FROM pg_indexes
WHERE schemaname = 'public' AND indexname IN
      ('idx_ledger_account_recent', 'idx_schedule_due', 'idx_application_account_recent')
ORDER BY indexname;

EXPLAIN (ANALYZE, BUFFERS)
SELECT entry_id, operation_id, amount_delta
FROM ledger_entry
WHERE account_id = (SELECT max(account_id) FROM account WHERE account_type = 'client')
ORDER BY entry_id DESC LIMIT 50;
SELECT c.relname AS table_name, t.tgname, p.proname AS function_name,
       CASE WHEN (t.tgtype & 2) <> 0 THEN 'BEFORE' ELSE 'AFTER' END AS timing,
       t.tginitdeferred AS deferred_to_commit
FROM pg_trigger t
JOIN pg_class c ON c.oid=t.tgrelid
JOIN pg_proc p ON p.oid=t.tgfoid
WHERE NOT t.tgisinternal AND c.relnamespace='public'::regnamespace
ORDER BY c.relname,t.tgname;

SELECT r.rolname, r.rolsuper, r.rolcreatedb,
       pg_has_role(r.oid,d.datdba,'USAGE') AS acts_as_database_owner,
       has_schema_privilege(r.oid,'public','CREATE') AS create_objects,
       has_table_privilege(r.oid,'account','UPDATE') AS change_account,
       has_table_privilege(r.oid,'account','TRUNCATE') AS truncate_accounts,
       has_table_privilege(r.oid,'app_user','SELECT') AS read_credentials,
       has_function_privilege(r.oid,'transfer(integer,integer,numeric,date)','EXECUTE') AS call_transfer
FROM pg_roles r JOIN pg_database d ON d.datname=current_database()
WHERE r.rolname='bank_app';

SELECT count(*) AS tables, count(*) FILTER (WHERE has_table_privilege('bank_app',oid,'DELETE')) AS deletable_tables
FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='r';

SELECT am.amname, count(*) AS indexes
FROM pg_class i JOIN pg_am am ON i.relam=am.oid
WHERE i.relnamespace='public'::regnamespace AND i.relkind='i'
GROUP BY am.amname ORDER BY am.amname;
COMMIT;
