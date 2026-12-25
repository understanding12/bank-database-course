-- Показ на демонстрационных данных. Все примеры можно выполнять по отдельности.
BEGIN READ ONLY;
SHOW transaction_isolation;

-- Сколько новых заявок у каждого продукта, включая продукты без заявок?
SELECT p.title, count(a.application_id) AS new_applications
FROM loan_product p
LEFT JOIN loan_application a ON a.product_id = p.product_id AND a.status = 'new'
GROUP BY p.product_id, p.title
ORDER BY new_applications DESC, p.product_id;

-- У каких заявок нет договора? Измените условие, чтобы показать только отказы.
SELECT a.application_id, a.status, p.title, a.amount, a.rejection_reason
FROM loan_application a
JOIN loan_product p USING (product_id)
LEFT JOIN loan l USING (application_id)
WHERE l.loan_id IS NULL
ORDER BY a.application_id DESC LIMIT 10;

-- План и факт. Для показа своего договора замените подзапрос на его номер.
SELECT s.loan_id, s.payment_no, s.due_date, s.amount_due,
       coalesce(sum(p.amount), 0) AS paid,
       s.amount_due - coalesce(sum(p.amount), 0) AS remaining
FROM payment_schedule s
LEFT JOIN payment p USING (schedule_id)
WHERE s.loan_id = (SELECT max(loan_id) FROM loan)
GROUP BY s.schedule_id
ORDER BY s.payment_no LIMIT 12;

-- Вывести клиентов с двумя и более договорами.
SELECT client_id, count(*) AS contracts, sum(amount) AS issued
FROM loan
GROUP BY client_id
HAVING count(*) >= 2
ORDER BY contracts DESC, client_id LIMIT 10;

-- Как менялся суммарный объём выдач клиента после каждого договора?
SELECT client_id, loan_id, issue_date, amount,
       sum(amount) OVER (PARTITION BY client_id ORDER BY issue_date, loan_id
                         ROWS UNBOUNDED PRECEDING) AS issued_so_far
FROM loan
ORDER BY client_id, issue_date, loan_id LIMIT 10;

-- Пустой результат означает, что не найдено несбалансированных операций.
SELECT o.operation_id, count(e.entry_id) AS entries, sum(e.amount_delta) AS net
FROM bank_operation o
LEFT JOIN ledger_entry e USING (operation_id)
GROUP BY o.operation_id
HAVING count(e.entry_id) < 2 OR sum(e.amount_delta) <> 0;

-- Определения индексов и фактический план на текущем объёме данных.
SELECT indexname, indexdef FROM pg_indexes
WHERE schemaname = 'public' AND indexname IN
      ('idx_ledger_account_recent', 'idx_schedule_due', 'idx_loan_client_date')
ORDER BY indexname;

-- План последних проводок клиента с наибольшим ID счёта.
EXPLAIN (ANALYZE, BUFFERS)
SELECT entry_id, operation_id, amount_delta
FROM ledger_entry
WHERE account_id = (SELECT max(account_id) FROM account WHERE account_type = 'client')
ORDER BY entry_id DESC LIMIT 50;
COMMIT;
