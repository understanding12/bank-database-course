-- 03_migration.sql: миграция лабораторной БД в схему курсовой.
-- Данные лабораторной сохраняются. Всё выполняется одной транзакцией:
-- при любой ошибке выполните ROLLBACK; и повторите после исправления.
-- Миграция применяется один раз через scripts/bootstrap.py.

BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist;

-- ---------------------------------------------------------------
-- 1. person: возраст больше не проверяется через CURRENT_DATE в CHECK
--    (проверка переедет в триггер на выдачу кредита)
-- ---------------------------------------------------------------
DO $$
DECLARE c RECORD;
BEGIN
    FOR c IN SELECT conname FROM pg_constraint
              WHERE conrelid = 'person'::regclass AND contype = 'c'
    LOOP
        EXECUTE format('ALTER TABLE person DROP CONSTRAINT %I', c.conname);
    END LOOP;
END $$;
ALTER TABLE person
    ADD CONSTRAINT person_birth_date_check CHECK (birth_date > DATE '1900-01-01');

-- ---------------------------------------------------------------
-- 2. employee: дата увольнения
-- ---------------------------------------------------------------
ALTER TABLE employee ADD COLUMN fired_at DATE;
ALTER TABLE employee
    ADD CONSTRAINT employee_fired_check CHECK (fired_at IS NULL OR fired_at >= hired_at);

-- ---------------------------------------------------------------
-- 3. Справочник продуктов (правила, которые раньше были зашиты в CHECK)
-- ---------------------------------------------------------------
CREATE TABLE loan_product (
    product_id      SERIAL PRIMARY KEY,
    product_type    VARCHAR(20) NOT NULL UNIQUE
                    CHECK (product_type IN ('consumer', 'mortgage', 'installment')),
    title           VARCHAR(100) NOT NULL,
    min_age         INT NOT NULL CHECK (min_age >= 18),
    min_term_months INT NOT NULL CHECK (min_term_months >= 6),
    max_term_months INT NOT NULL CHECK (max_term_months <= 300),
    CHECK (max_term_months >= min_term_months)
);

INSERT INTO loan_product (product_type, title, min_age, min_term_months, max_term_months) VALUES
('consumer',    'Потребительский кредит', 18,  6, 120),
('mortgage',    'Ипотека',                21, 60, 300),
('installment', 'Рассрочка',              18,  6,   6);

-- ---------------------------------------------------------------
-- 4. История предельных ставок (периоды не пересекаются)
-- ---------------------------------------------------------------
CREATE TABLE product_rate (
    rate_id    SERIAL PRIMARY KEY,
    product_id INT NOT NULL
               REFERENCES loan_product(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    max_rate   NUMERIC(5,2) NOT NULL CHECK (max_rate BETWEEN 0 AND 40),
    valid_from DATE NOT NULL,
    valid_to   DATE,
    CHECK (valid_to IS NULL OR valid_to > valid_from),
    EXCLUDE USING gist (
        product_id WITH =,
        daterange(valid_from, valid_to, '[)') WITH &&
    )
);

INSERT INTO product_rate (product_id, max_rate, valid_from, valid_to)
SELECT product_id, 22.00, DATE '2020-01-01', DATE '2026-01-01'
  FROM loan_product WHERE product_type = 'consumer'
UNION ALL
SELECT product_id, 25.00, DATE '2026-01-01', NULL::date
  FROM loan_product WHERE product_type = 'consumer'
UNION ALL
SELECT product_id, 40.00, DATE '2020-01-01', NULL::date
  FROM loan_product WHERE product_type = 'mortgage'
UNION ALL
SELECT product_id, 0.00, DATE '2020-01-01', NULL::date
  FROM loan_product WHERE product_type = 'installment';

-- ---------------------------------------------------------------
-- 5. Счета: по одному клиентскому счёту каждому клиенту и один банковский
-- ---------------------------------------------------------------
CREATE TABLE account (
    account_id     SERIAL PRIMARY KEY,
    account_number VARCHAR(20) NOT NULL UNIQUE,
    account_type   VARCHAR(10) NOT NULL CHECK (account_type IN ('client', 'bank')),
    client_id      INT REFERENCES client(client_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    balance        NUMERIC(14,2) NOT NULL DEFAULT 0,
    opened_at      DATE NOT NULL DEFAULT CURRENT_DATE,
    CHECK (
        (account_type = 'client' AND client_id IS NOT NULL) OR
        (account_type = 'bank'   AND client_id IS NULL)
    ),
    CHECK (account_type = 'bank' OR balance >= 0)
);

INSERT INTO account (account_number, account_type, client_id, opened_at)
SELECT 'ACC' || LPAD(client_id::text, 10, '0'), 'client', client_id, registered_at
  FROM client;

INSERT INTO account (account_number, account_type, client_id)
VALUES ('BANK000000001', 'bank', NULL);

-- ---------------------------------------------------------------
-- 6. loan: связь со справочником и со счётом, новый статус
-- ---------------------------------------------------------------
ALTER TABLE loan ADD COLUMN product_id INT;
ALTER TABLE loan ADD COLUMN account_id INT;

UPDATE loan l SET product_id = p.product_id
  FROM loan_product p WHERE p.product_type = l.product_type;

UPDATE loan l SET account_id = a.account_id
  FROM account a WHERE a.client_id = l.client_id AND a.account_type = 'client';

ALTER TABLE loan ALTER COLUMN product_id SET NOT NULL;
ALTER TABLE loan ALTER COLUMN account_id SET NOT NULL;

ALTER TABLE loan ADD CONSTRAINT loan_product_id_fkey FOREIGN KEY (product_id)
    REFERENCES loan_product(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT;
ALTER TABLE loan ADD CONSTRAINT loan_account_id_fkey FOREIGN KEY (account_id)
    REFERENCES account(account_id) ON DELETE RESTRICT ON UPDATE RESTRICT;

-- правила видов кредитов теперь в справочнике и в триггерах
ALTER TABLE loan DROP CONSTRAINT loan_product_rules;
ALTER TABLE loan DROP COLUMN product_type;

-- статус: добавляем 'overdue'
DO $$
DECLARE c RECORD;
BEGIN
    FOR c IN SELECT conname FROM pg_constraint
              WHERE conrelid = 'loan'::regclass AND contype = 'c'
                AND pg_get_constraintdef(oid) LIKE '%closed%'
    LOOP
        EXECUTE format('ALTER TABLE loan DROP CONSTRAINT %I', c.conname);
    END LOOP;
END $$;
ALTER TABLE loan
    ADD CONSTRAINT loan_status_check CHECK (status IN ('active', 'overdue', 'closed'));

-- ---------------------------------------------------------------
-- 7. Созаёмщики и поручители (M:N)
-- ---------------------------------------------------------------
CREATE TABLE loan_borrower (
    loan_id   INT NOT NULL REFERENCES loan(loan_id)
              ON DELETE CASCADE ON UPDATE RESTRICT,
    client_id INT NOT NULL REFERENCES client(client_id)
              ON DELETE RESTRICT ON UPDATE RESTRICT,
    role      VARCHAR(20) NOT NULL CHECK (role IN ('co_borrower', 'guarantor')),
    PRIMARY KEY (loan_id, client_id)
);

-- пример: к ипотеке добавляем созаёмщика (клиент 1), основной заёмщик другой
INSERT INTO loan_borrower (loan_id, client_id, role)
SELECT l.loan_id, 1, 'co_borrower'
  FROM loan l JOIN loan_product p ON p.product_id = l.product_id
 WHERE p.product_type = 'mortgage' AND l.client_id <> 1;

-- ---------------------------------------------------------------
-- 8. Остаток по договору (1:1), считаем по существующему графику и платежам
-- ---------------------------------------------------------------
CREATE TABLE loan_balance (
    loan_id   INT PRIMARY KEY REFERENCES loan(loan_id)
              ON DELETE CASCADE ON UPDATE RESTRICT,
    total_due NUMERIC(14,2) NOT NULL CHECK (total_due > 0),
    paid      NUMERIC(14,2) NOT NULL DEFAULT 0,
    CHECK (paid >= 0 AND paid <= total_due)
);

INSERT INTO loan_balance (loan_id, total_due, paid)
SELECT s.loan_id, SUM(s.amount_due), COALESCE(SUM(p.amount), 0)
  FROM payment_schedule s
  LEFT JOIN payment p ON p.schedule_id = s.schedule_id
 GROUP BY s.loan_id;

-- ---------------------------------------------------------------
-- 9. Журнал денег: операции и проводки
-- ---------------------------------------------------------------
CREATE TABLE bank_operation (
    operation_id   BIGSERIAL PRIMARY KEY,
    operation_type VARCHAR(20) NOT NULL
                   CHECK (operation_type IN ('loan_disbursement', 'loan_payment', 'deposit', 'transfer')),
    employee_id    INT REFERENCES employee(employee_id)
                   ON DELETE RESTRICT ON UPDATE RESTRICT,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    note           TEXT
);

CREATE TABLE ledger_entry (
    entry_id     BIGSERIAL PRIMARY KEY,
    operation_id BIGINT NOT NULL REFERENCES bank_operation(operation_id)
                 ON DELETE RESTRICT ON UPDATE RESTRICT,
    account_id   INT NOT NULL REFERENCES account(account_id)
                 ON DELETE RESTRICT ON UPDATE RESTRICT,
    amount_delta NUMERIC(14,2) NOT NULL CHECK (amount_delta <> 0)
);

-- выдача кредита: банк -> счёт клиента
INSERT INTO bank_operation (operation_type, employee_id, created_at, note)
SELECT 'loan_disbursement', l.employee_id, l.issue_date::timestamptz,
       'Миграция: выдача по договору ' || l.loan_id
  FROM loan l;

INSERT INTO ledger_entry (operation_id, account_id, amount_delta)
SELECT o.operation_id, l.account_id, l.amount
  FROM loan l
  JOIN bank_operation o
    ON o.operation_type = 'loan_disbursement'
   AND o.note = 'Миграция: выдача по договору ' || l.loan_id;

INSERT INTO ledger_entry (operation_id, account_id, amount_delta)
SELECT o.operation_id, (SELECT account_id FROM account WHERE account_type = 'bank'), -l.amount
  FROM loan l
  JOIN bank_operation o
    ON o.operation_type = 'loan_disbursement'
   AND o.note = 'Миграция: выдача по договору ' || l.loan_id;

-- существующие платежи: счёт клиента -> банк
ALTER TABLE payment ADD COLUMN operation_id BIGINT;

INSERT INTO bank_operation (operation_type, created_at, note)
SELECT 'loan_payment', p.paid_at::timestamptz,
       'Миграция: платёж ' || p.payment_id
  FROM payment p;

UPDATE payment p SET operation_id = o.operation_id
  FROM bank_operation o
 WHERE o.operation_type = 'loan_payment'
   AND o.note = 'Миграция: платёж ' || p.payment_id;

INSERT INTO ledger_entry (operation_id, account_id, amount_delta)
SELECT p.operation_id, l.account_id, -p.amount
  FROM payment p
  JOIN payment_schedule s ON s.schedule_id = p.schedule_id
  JOIN loan l ON l.loan_id = s.loan_id;

INSERT INTO ledger_entry (operation_id, account_id, amount_delta)
SELECT p.operation_id, (SELECT account_id FROM account WHERE account_type = 'bank'), p.amount
  FROM payment p;

ALTER TABLE payment ALTER COLUMN operation_id SET NOT NULL;
ALTER TABLE payment ADD CONSTRAINT payment_operation_id_fkey FOREIGN KEY (operation_id)
    REFERENCES bank_operation(operation_id) ON DELETE RESTRICT ON UPDATE RESTRICT;
ALTER TABLE payment ADD CONSTRAINT payment_operation_id_key UNIQUE (operation_id);

-- допускаем частичные платежи: один пункт графика можно оплатить несколькими платежами
ALTER TABLE payment DROP CONSTRAINT IF EXISTS payment_schedule_id_key;

-- текущие балансы счетов = сумма проводок
UPDATE account a SET balance = COALESCE(
    (SELECT SUM(e.amount_delta) FROM ledger_entry e WHERE e.account_id = a.account_id), 0);

-- ---------------------------------------------------------------
-- 10. Журнал аудита (заполняется триггерами в следующем файле)
-- ---------------------------------------------------------------
CREATE TABLE audit_log (
    audit_id   BIGSERIAL PRIMARY KEY,
    table_name VARCHAR(50) NOT NULL,
    operation  VARCHAR(10) NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
    row_id     TEXT,
    old_data   JSONB,
    new_data   JSONB,
    changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    changed_by TEXT NOT NULL DEFAULT current_user
);

COMMIT;

-- ---------------------------------------------------------------
-- Проверка после миграции
-- ---------------------------------------------------------------
SELECT (SELECT COUNT(*) FROM person)           AS person,
       (SELECT COUNT(*) FROM client)           AS client,
       (SELECT COUNT(*) FROM employee)         AS employee,
       (SELECT COUNT(*) FROM loan)             AS loan,
       (SELECT COUNT(*) FROM payment_schedule) AS schedule,
       (SELECT COUNT(*) FROM payment)          AS payment,
       (SELECT COUNT(*) FROM account)          AS account,
       (SELECT COUNT(*) FROM bank_operation)   AS operations,
       (SELECT COUNT(*) FROM ledger_entry)     AS entries;
