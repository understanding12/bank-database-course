-- 02_data_lab.sql: тестовые данные
-- Очищает строки таблиц (сами таблицы остаются) и сбрасывает счётчики id
TRUNCATE payment, payment_schedule, loan, employee, client, person RESTART IDENTITY CASCADE;

-- 1. Люди (person_id 1..5)
INSERT INTO person (full_name, passport, phone, birth_date) VALUES
('Петров Иван Алексеевич',       '4672 383773', '+79851650791',   '1985-03-12'),  -- 1 клиент
('Ямская Евгения Сергеевна',     '4399 938318', '+79017586602',   '1992-07-25'),  -- 2 клиент
('Первомайский Олег Дмитриевич', '4142 978362', '+7926896469',    '1978-11-22'),  -- 3 сотрудник
('Илуб Виктор Александрович',    '4504 597181', '+7980288674555', '1988-01-30'),  -- 4 сотрудник И клиент
('Новиков Артём Павлович',       '4505 555555', '+79038469085',   '2007-05-10');  -- 5 клиент, 19 лет

-- 2. Клиенты (client_id 1..4)
INSERT INTO client (person_id, registered_at) VALUES
(1, '2019-01-10'),   -- 1 Петров
(2, '2023-12-07'),   -- 2 Ямская
(4, '2025-04-05'),   -- 3 Илуб (он же сотрудник)
(5, '2026-08-01');   -- 4 Новиков

-- 3. Сотрудники-менеджеры (employee_id 1..2)
INSERT INTO employee (person_id, hired_at, salary) VALUES
(3, '2020-06-01', 85000.00),   -- 1 Первомайский
(4, '2022-09-15', 78000.00);   -- 2 Илуб

-- 4. Кредитные договоры (loan_id 1..4)
INSERT INTO loan (client_id, employee_id, product_type, amount, rate, term_months, issue_date) VALUES
(1, 1, 'consumer',     120000.00, 18.00, 12, '2026-01-15'),  -- 1 кредит на год
(2, 2, 'mortgage',    3000000.00, 15.00, 60, '2026-03-01'),  -- 2 ипотека на 5 лет
(3, 1, 'installment',   60000.00,  0.00,  6, '2026-04-01'),  -- 3 рассрочка, будет погашена
(4, 2, 'consumer',      80000.00, 10.00,  6, '2026-10-20');  -- 4 свежий кредит, платежей нет

-- 5. График платежей: один запрос на все договоры (84 строки)
-- сумма к выплате = сумма * (1 + ставка/100 * годы), делим поровну на месяцы
INSERT INTO payment_schedule (loan_id, payment_no, due_date, amount_due)
SELECT l.loan_id,
       n,
       l.issue_date + make_interval(months => n),
       ROUND(l.amount * (1 + l.rate / 100 * l.term_months / 12.0) / l.term_months, 2)
FROM loan l, generate_series(1, l.term_months) AS n;

-- 6. Платежи: ровно 10 штук
INSERT INTO payment (schedule_id, paid_at, amount)
SELECT s.schedule_id, s.due_date, s.amount_due
FROM payment_schedule s
WHERE (s.loan_id = 1 AND s.payment_no <= 3)   -- 3 платежа по кредиту
   OR (s.loan_id = 2 AND s.payment_no = 1)    -- 1 платёж по ипотеке
   OR (s.loan_id = 3);                        -- 6 платежей: рассрочка выплачена целиком

-- 7. Рассрочка выплачена, закрываем договор
UPDATE loan SET status = 'closed' WHERE loan_id = 3;

-- Проверка количества строк
SELECT (SELECT COUNT(*) FROM person)           AS person,
       (SELECT COUNT(*) FROM client)           AS client,
       (SELECT COUNT(*) FROM employee)         AS employee,
       (SELECT COUNT(*) FROM loan)             AS loan,
       (SELECT COUNT(*) FROM payment_schedule) AS schedule,
       (SELECT COUNT(*) FROM payment)          AS payment;
