INSERT INTO person (person_id, passport, phone, birth_date, last_name, first_name, middle_name) VALUES
	(1, '4672 383773', '+79851650791', '1985-03-12', 'Петров', 'Иван', 'Алексеевич'),
	(2, '4399 938318', '+79017586602', '1992-07-25', 'Ямская', 'Евгения', 'Сергеевна'),
	(5, '4505 555555', '+79038469085', '2007-05-10', 'Новиков', 'Артём', 'Павлович'),
	(3, '4142 978362', '+79268964690', '1978-11-22', 'Первомайский', 'Олег', 'Дмитриевич'),
	(4, '4504 597181', '+79802886745', '1988-01-30', 'Илуб', 'Виктор', 'Александрович');

INSERT INTO client (client_id, person_id, registered_at) VALUES
	(1, 1, '2019-01-10'),
	(2, 2, '2023-12-07'),
	(3, 4, '2025-04-05'),
	(4, 5, '2026-08-01');

INSERT INTO account (account_id, account_number, account_type, client_id, balance, opened_at) VALUES
	(1, 'ACC0000000001', 'client', 1, 84600.00, '2019-01-10'),
	(2, 'ACC0000000002', 'client', 2, 2912500.00, '2023-12-07'),
	(3, 'ACC0000000003', 'client', 3, 0.00, '2025-04-05'),
	(4, 'ACC0000000004', 'client', 4, 80000.00, '2026-08-01'),
	(5, 'BANK000000001', 'bank', NULL, -3077100.00, '2020-01-01');

INSERT INTO employee (employee_id, person_id, hired_at, salary, fired_at) VALUES
	(1, 3, '2020-06-01', 85000.00, NULL),
	(2, 4, '2022-09-15', 78000.00, NULL);

INSERT INTO audit_log (audit_id, table_name, operation, row_id, old_data, new_data, changed_at, changed_by) VALUES
	(1, 'account', 'UPDATE', '5', '{"balance": -3077100.00, "client_id": null, "opened_at": "2026-12-25", "account_id": 5, "account_type": "bank", "account_number": "BANK000000001"}', '{"balance": -3077100.00, "client_id": null, "opened_at": "2020-01-01", "account_id": 5, "account_type": "bank", "account_number": "BANK000000001"}', '2026-12-25 18:30:39.265286+03', 'bank_owner'),
	(2, 'loan', 'UPDATE', '1', '{"rate": 18.00, "amount": 120000.00, "status": "active", "loan_id": 1, "client_id": 1, "account_id": 1, "issue_date": "2026-01-15", "product_id": 1, "employee_id": 1, "term_months": 12, "application_id": null}', '{"rate": 18.00, "amount": 120000.00, "status": "active", "loan_id": 1, "client_id": 1, "account_id": 1, "issue_date": "2026-01-15", "product_id": 1, "employee_id": 1, "term_months": 12, "application_id": 1}', '2026-12-25 18:30:39.265286+03', 'bank_owner'),
	(3, 'loan', 'UPDATE', '2', '{"rate": 15.00, "amount": 3000000.00, "status": "active", "loan_id": 2, "client_id": 2, "account_id": 2, "issue_date": "2026-03-01", "product_id": 2, "employee_id": 2, "term_months": 60, "application_id": null}', '{"rate": 15.00, "amount": 3000000.00, "status": "active", "loan_id": 2, "client_id": 2, "account_id": 2, "issue_date": "2026-03-01", "product_id": 2, "employee_id": 2, "term_months": 60, "application_id": 2}', '2026-12-25 18:30:39.265286+03', 'bank_owner'),
	(4, 'loan', 'UPDATE', '3', '{"rate": 0.00, "amount": 60000.00, "status": "closed", "loan_id": 3, "client_id": 3, "account_id": 3, "issue_date": "2026-04-01", "product_id": 3, "employee_id": 1, "term_months": 6, "application_id": null}', '{"rate": 0.00, "amount": 60000.00, "status": "closed", "loan_id": 3, "client_id": 3, "account_id": 3, "issue_date": "2026-04-01", "product_id": 3, "employee_id": 1, "term_months": 6, "application_id": 3}', '2026-12-25 18:30:39.265286+03', 'bank_owner'),
	(5, 'loan', 'UPDATE', '4', '{"rate": 10.00, "amount": 80000.00, "status": "active", "loan_id": 4, "client_id": 4, "account_id": 4, "issue_date": "2026-10-20", "product_id": 1, "employee_id": 2, "term_months": 6, "application_id": null}', '{"rate": 10.00, "amount": 80000.00, "status": "active", "loan_id": 4, "client_id": 4, "account_id": 4, "issue_date": "2026-10-20", "product_id": 1, "employee_id": 2, "term_months": 6, "application_id": 4}', '2026-12-25 18:30:39.265286+03', 'bank_owner');

INSERT INTO bank_operation (operation_id, operation_type, employee_id, created_at, note) VALUES
	(1, 'loan_disbursement', 1, '2026-01-15 00:00:00+03', 'Выдача по договору по договору 1'),
	(2, 'loan_disbursement', 2, '2026-03-01 00:00:00+03', 'Выдача по договору по договору 2'),
	(3, 'loan_disbursement', 2, '2026-10-20 00:00:00+03', 'Выдача по договору по договору 4'),
	(4, 'loan_disbursement', 1, '2026-04-01 00:00:00+03', 'Выдача по договору по договору 3'),
	(5, 'loan_payment', NULL, '2026-02-15 00:00:00+03', 'Погашение кредита 1'),
	(6, 'loan_payment', NULL, '2026-03-15 00:00:00+03', 'Погашение кредита 2'),
	(7, 'loan_payment', NULL, '2026-04-15 00:00:00+03', 'Погашение кредита 3'),
	(8, 'loan_payment', NULL, '2026-04-01 00:00:00+03', 'Погашение кредита 4'),
	(9, 'loan_payment', NULL, '2026-05-01 00:00:00+03', 'Погашение кредита 5'),
	(10, 'loan_payment', NULL, '2026-06-01 00:00:00+03', 'Погашение кредита 6'),
	(11, 'loan_payment', NULL, '2026-07-01 00:00:00+03', 'Погашение кредита 7'),
	(12, 'loan_payment', NULL, '2026-08-01 00:00:00+03', 'Погашение кредита 8'),
	(13, 'loan_payment', NULL, '2026-09-01 00:00:00+03', 'Погашение кредита 9'),
	(14, 'loan_payment', NULL, '2026-10-01 00:00:00+03', 'Погашение кредита 10');

INSERT INTO ledger_entry (entry_id, operation_id, account_id, amount_delta) VALUES
	(1, 1, 1, 120000.00),
	(2, 2, 2, 3000000.00),
	(3, 3, 4, 80000.00),
	(4, 4, 3, 60000.00),
	(5, 1, 5, -120000.00),
	(6, 2, 5, -3000000.00),
	(7, 3, 5, -80000.00),
	(8, 4, 5, -60000.00),
	(9, 5, 1, -11800.00),
	(10, 6, 1, -11800.00),
	(11, 7, 1, -11800.00),
	(12, 8, 2, -87500.00),
	(13, 9, 3, -10000.00),
	(14, 10, 3, -10000.00),
	(15, 11, 3, -10000.00),
	(16, 12, 3, -10000.00),
	(17, 13, 3, -10000.00),
	(18, 14, 3, -10000.00),
	(19, 5, 5, 11800.00),
	(20, 6, 5, 11800.00);
INSERT INTO ledger_entry (entry_id, operation_id, account_id, amount_delta) VALUES
	(21, 7, 5, 11800.00),
	(22, 8, 5, 87500.00),
	(23, 9, 5, 10000.00),
	(24, 10, 5, 10000.00),
	(25, 11, 5, 10000.00),
	(26, 12, 5, 10000.00),
	(27, 13, 5, 10000.00),
	(28, 14, 5, 10000.00);

INSERT INTO loan_product (product_id, product_type, title, min_age, min_term_months, max_term_months) VALUES
	(1, 'consumer', 'Потребительский кредит', 18, 6, 120),
	(2, 'mortgage', 'Ипотека', 21, 60, 300),
	(3, 'installment', 'Рассрочка', 18, 6, 6);

INSERT INTO loan_application (application_id, product_id, account_id, amount, term_months, status, created_at, decided_at, decided_by, rejection_reason) VALUES
	(1, 1, 1, 120000.00, 12, 'approved', '2026-01-15', '2026-01-15', 1, NULL),
	(2, 2, 2, 3000000.00, 60, 'approved', '2026-03-01', '2026-03-01', 2, NULL),
	(3, 3, 3, 60000.00, 6, 'approved', '2026-04-01', '2026-04-01', 1, NULL),
	(4, 1, 4, 80000.00, 6, 'approved', '2026-10-20', '2026-10-20', 2, NULL);

INSERT INTO loan (loan_id, rate, issue_date, status, application_id) VALUES
	(1, 18.00, '2026-01-15', 'active', 1),
	(2, 15.00, '2026-03-01', 'active', 2),
	(3, 0.00, '2026-04-01', 'closed', 3),
	(4, 10.00, '2026-10-20', 'active', 4);

INSERT INTO loan_balance (loan_id, total_due, paid) VALUES
	(3, 60000.00, 60000.00),
	(4, 84000.00, 0.00),
	(2, 5250000.00, 87500.00),
	(1, 141600.00, 35400.00);

INSERT INTO loan_borrower (loan_id, client_id, role) VALUES
	(2, 1, 'co_borrower');

INSERT INTO payment_schedule (schedule_id, loan_id, payment_no, due_date, amount_due) VALUES
	(1, 1, 1, '2026-02-15', 11800.00),
	(2, 1, 2, '2026-03-15', 11800.00),
	(3, 1, 3, '2026-04-15', 11800.00),
	(4, 1, 4, '2026-05-15', 11800.00),
	(5, 1, 5, '2026-06-15', 11800.00),
	(6, 1, 6, '2026-07-15', 11800.00),
	(7, 1, 7, '2026-08-15', 11800.00),
	(8, 1, 8, '2026-09-15', 11800.00),
	(9, 1, 9, '2026-10-15', 11800.00),
	(10, 1, 10, '2026-11-15', 11800.00),
	(11, 1, 11, '2026-12-15', 11800.00),
	(12, 1, 12, '2027-01-15', 11800.00),
	(13, 2, 1, '2026-04-01', 87500.00),
	(14, 2, 2, '2026-05-01', 87500.00),
	(15, 2, 3, '2026-06-01', 87500.00),
	(16, 2, 4, '2026-07-01', 87500.00),
	(17, 2, 5, '2026-08-01', 87500.00),
	(18, 2, 6, '2026-09-01', 87500.00),
	(19, 2, 7, '2026-10-01', 87500.00),
	(20, 2, 8, '2026-11-01', 87500.00);
INSERT INTO payment_schedule (schedule_id, loan_id, payment_no, due_date, amount_due) VALUES
	(21, 2, 9, '2026-12-01', 87500.00),
	(22, 2, 10, '2027-01-01', 87500.00),
	(23, 2, 11, '2027-02-01', 87500.00),
	(24, 2, 12, '2027-03-01', 87500.00),
	(25, 2, 13, '2027-04-01', 87500.00),
	(26, 2, 14, '2027-05-01', 87500.00),
	(27, 2, 15, '2027-06-01', 87500.00),
	(28, 2, 16, '2027-07-01', 87500.00),
	(29, 2, 17, '2027-08-01', 87500.00),
	(30, 2, 18, '2027-09-01', 87500.00),
	(31, 2, 19, '2027-10-01', 87500.00),
	(32, 2, 20, '2027-11-01', 87500.00),
	(33, 2, 21, '2027-12-01', 87500.00),
	(34, 2, 22, '2028-01-01', 87500.00),
	(35, 2, 23, '2028-02-01', 87500.00),
	(36, 2, 24, '2028-03-01', 87500.00),
	(37, 2, 25, '2028-04-01', 87500.00),
	(38, 2, 26, '2028-05-01', 87500.00),
	(39, 2, 27, '2028-06-01', 87500.00),
	(40, 2, 28, '2028-07-01', 87500.00);
INSERT INTO payment_schedule (schedule_id, loan_id, payment_no, due_date, amount_due) VALUES
	(41, 2, 29, '2028-08-01', 87500.00),
	(42, 2, 30, '2028-09-01', 87500.00),
	(43, 2, 31, '2028-10-01', 87500.00),
	(44, 2, 32, '2028-11-01', 87500.00),
	(45, 2, 33, '2028-12-01', 87500.00),
	(46, 2, 34, '2029-01-01', 87500.00),
	(47, 2, 35, '2029-02-01', 87500.00),
	(48, 2, 36, '2029-03-01', 87500.00),
	(49, 2, 37, '2029-04-01', 87500.00),
	(50, 2, 38, '2029-05-01', 87500.00),
	(51, 2, 39, '2029-06-01', 87500.00),
	(52, 2, 40, '2029-07-01', 87500.00),
	(53, 2, 41, '2029-08-01', 87500.00),
	(54, 2, 42, '2029-09-01', 87500.00),
	(55, 2, 43, '2029-10-01', 87500.00),
	(56, 2, 44, '2029-11-01', 87500.00),
	(57, 2, 45, '2029-12-01', 87500.00),
	(58, 2, 46, '2030-01-01', 87500.00),
	(59, 2, 47, '2030-02-01', 87500.00),
	(60, 2, 48, '2030-03-01', 87500.00);
INSERT INTO payment_schedule (schedule_id, loan_id, payment_no, due_date, amount_due) VALUES
	(61, 2, 49, '2030-04-01', 87500.00),
	(62, 2, 50, '2030-05-01', 87500.00),
	(63, 2, 51, '2030-06-01', 87500.00),
	(64, 2, 52, '2030-07-01', 87500.00),
	(65, 2, 53, '2030-08-01', 87500.00),
	(66, 2, 54, '2030-09-01', 87500.00),
	(67, 2, 55, '2030-10-01', 87500.00),
	(68, 2, 56, '2030-11-01', 87500.00),
	(69, 2, 57, '2030-12-01', 87500.00),
	(70, 2, 58, '2031-01-01', 87500.00),
	(71, 2, 59, '2031-02-01', 87500.00),
	(72, 2, 60, '2031-03-01', 87500.00),
	(73, 3, 1, '2026-05-01', 10000.00),
	(74, 3, 2, '2026-06-01', 10000.00),
	(75, 3, 3, '2026-07-01', 10000.00),
	(76, 3, 4, '2026-08-01', 10000.00),
	(77, 3, 5, '2026-09-01', 10000.00),
	(78, 3, 6, '2026-10-01', 10000.00),
	(79, 4, 1, '2026-11-20', 14000.00),
	(80, 4, 2, '2026-12-20', 14000.00);
INSERT INTO payment_schedule (schedule_id, loan_id, payment_no, due_date, amount_due) VALUES
	(81, 4, 3, '2027-01-20', 14000.00),
	(82, 4, 4, '2027-02-20', 14000.00),
	(83, 4, 5, '2027-03-20', 14000.00),
	(84, 4, 6, '2027-04-20', 14000.00);

INSERT INTO payment (schedule_id, paid_at, amount, operation_id) VALUES
	(1, '2026-02-15', 11800.00, 5),
	(2, '2026-03-15', 11800.00, 6),
	(3, '2026-04-15', 11800.00, 7),
	(13, '2026-04-01', 87500.00, 8),
	(73, '2026-05-01', 10000.00, 9),
	(74, '2026-06-01', 10000.00, 10),
	(75, '2026-07-01', 10000.00, 11),
	(76, '2026-08-01', 10000.00, 12),
	(77, '2026-09-01', 10000.00, 13),
	(78, '2026-10-01', 10000.00, 14);

INSERT INTO product_rate (rate_id, product_id, max_rate, valid_from, valid_to) VALUES
	(1, 1, 22.00, '2020-01-01', '2026-01-01'),
	(2, 1, 25.00, '2026-01-01', NULL),
	(3, 2, 40.00, '2020-01-01', NULL),
	(4, 3, 0.00, '2020-01-01', NULL);

SELECT pg_catalog.setval('account_account_id_seq', 21, true);

SELECT pg_catalog.setval('app_user_user_id_seq', 1, false);

SELECT pg_catalog.setval('audit_log_audit_id_seq', 120, true);

SELECT pg_catalog.setval('bank_operation_operation_id_seq', 59, true);

SELECT pg_catalog.setval('client_client_id_seq', 19, true);

SELECT pg_catalog.setval('employee_employee_id_seq', 2, true);

SELECT pg_catalog.setval('ledger_entry_entry_id_seq', 115, true);

SELECT pg_catalog.setval('loan_application_application_id_seq', 25, true);

SELECT pg_catalog.setval('loan_loan_id_seq', 19, true);

SELECT pg_catalog.setval('loan_product_product_id_seq', 3, true);

SELECT pg_catalog.setval('payment_schedule_schedule_id_seq', 396, true);

SELECT pg_catalog.setval('person_person_id_seq', 20, true);

SELECT pg_catalog.setval('product_rate_rate_id_seq', 5, true);
