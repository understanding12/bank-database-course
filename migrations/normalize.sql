LOCK TABLE person, account, loan_application, loan, payment, penalty IN ACCESS EXCLUSIVE MODE;
DO $$
BEGIN
    IF EXISTS (SELECT FROM person WHERE btrim(full_name) !~ '^[^[:space:]]+[[:space:]]+[^[:space:]]+') THEN
        RAISE EXCEPTION 'Уточните фамилию и имя у записей с незаполненным ФИО до обновления';
    END IF;
    IF EXISTS (SELECT FROM loan_application a JOIN account c USING(account_id)
               WHERE a.client_id IS DISTINCT FROM c.client_id OR c.account_type <> 'client')
       OR EXISTS (SELECT FROM loan l JOIN loan_application a USING(application_id)
                  WHERE a.status <> 'approved' OR
                   (l.client_id,l.employee_id,l.amount,l.term_months,l.account_id,l.product_id)
                   IS DISTINCT FROM
                   (a.client_id,a.decided_by,a.amount,a.term_months,a.account_id,a.product_id)) THEN
        RAISE EXCEPTION 'Обновление остановлено: сведения договора, заявки или счёта расходятся';
    END IF;
END $$;

DROP VIEW report_contracts, report_clients_without_loans, report_repeat_borrowers,
          report_employee_rank, report_unpaid_contracts, report_payment_running, v_loan_summary;
DROP MATERIALIZED VIEW mv_monthly_cashflow;

ALTER TABLE person ADD COLUMN last_name text, ADD COLUMN first_name text, ADD COLUMN middle_name text;

ALTER TABLE person DROP CONSTRAINT IF EXISTS person_phone_11;
WITH names AS (
    SELECT person_id, regexp_split_to_array(btrim(full_name), '[[:space:]]+') AS part FROM person
)
UPDATE person p
SET last_name = n.part[1], first_name = n.part[2],
    middle_name = nullif(array_to_string(n.part[3:], ' '),'')
FROM names n WHERE n.person_id = p.person_id;
ALTER TABLE person
    ALTER COLUMN last_name SET NOT NULL,
    ALTER COLUMN first_name SET NOT NULL,
    ADD CONSTRAINT surname_present CHECK (length(btrim(last_name)) BETWEEN 1 AND 150),
    ADD CONSTRAINT given_name_present CHECK (length(btrim(first_name)) BETWEEN 1 AND 150),
    ADD CONSTRAINT patronymic_present CHECK (length(btrim(middle_name)) BETWEEN 1 AND 150),
    DROP COLUMN full_name;

ALTER TABLE person ADD CONSTRAINT person_phone_11
    CHECK (phone ~ '^(\+7|8)[0-9]{10}$') NOT VALID;
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM person WHERE phone !~ '^(\+7|8)[0-9]{10}$') THEN
        ALTER TABLE person VALIDATE CONSTRAINT person_phone_11;
    END IF;
END $$;

ALTER TABLE payment DROP CONSTRAINT payment_pkey, DROP CONSTRAINT payment_operation_id_key,
    DROP COLUMN payment_id, ADD PRIMARY KEY(operation_id);
ALTER TABLE penalty DROP CONSTRAINT penalty_pkey, DROP CONSTRAINT penalty_schedule_id_accrued_on_key,
    DROP COLUMN penalty_id, ADD PRIMARY KEY(schedule_id,accrued_on);

ALTER TABLE loan_application DROP COLUMN client_id;
ALTER TABLE loan DROP COLUMN client_id, DROP COLUMN employee_id, DROP COLUMN product_id,
    DROP COLUMN account_id, DROP COLUMN amount, DROP COLUMN term_months;

DROP FUNCTION auth_register(text,text,text,text,text,date);
DROP FUNCTION create_client(text,text,text,date,date);
DROP FUNCTION update_client(int,text,text);

DROP TRIGGER IF EXISTS trg_account_owner ON account;
DROP TRIGGER IF EXISTS trg_application ON loan_application;
DROP TRIGGER IF EXISTS trg_approved_application ON loan;
DROP TRIGGER IF EXISTS trg_audit_account ON account;
DROP TRIGGER IF EXISTS trg_audit_loan ON loan;
DROP TRIGGER IF EXISTS trg_client_adult ON client;
DROP TRIGGER IF EXISTS trg_ledger_apply ON ledger_entry;
DROP TRIGGER IF EXISTS trg_ledger_immutable ON ledger_entry;
DROP TRIGGER IF EXISTS trg_loan_rules ON loan;
DROP TRIGGER IF EXISTS trg_operation_balanced ON ledger_entry;
DROP TRIGGER IF EXISTS trg_operation_complete ON bank_operation;
DROP TRIGGER IF EXISTS trg_product_limits ON loan_application;
