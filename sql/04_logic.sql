-- 04_logic.sql: серверная логика после миграции 03_migration.sql.
-- Базовый этап версии 1. После 05_extension.sql повторно НЕ выполнять:
-- расширение версии 2 заменяет процедуры на операции с заявками.
-- Содержит: представление, функции, процедуру, триггеры, аудит.
-- Файл можно запускать повторно (CREATE OR REPLACE / DROP TRIGGER IF EXISTS).

-- =====================================================================
-- 0. Представление: состояние каждого пункта графика (план и факт)
-- =====================================================================
CREATE OR REPLACE VIEW v_schedule_status AS
SELECT s.schedule_id,
       s.loan_id,
       s.payment_no,
       s.due_date,
       s.amount_due,
       COALESCE(SUM(p.amount), 0)                    AS paid,
       s.amount_due - COALESCE(SUM(p.amount), 0)     AS remaining
  FROM payment_schedule s
  LEFT JOIN payment p ON p.schedule_id = s.schedule_id
 GROUP BY s.schedule_id;

-- =====================================================================
-- 1. Триггер: бизнес-правила выдачи кредита
--    возраст, срок и ставка по справочнику, сотрудник не себе,
--    договор не раньше регистрации клиента, счёт принадлежит клиенту,
--    сотрудник работает в банке на дату договора
-- =====================================================================
CREATE OR REPLACE FUNCTION check_loan_rules() RETURNS trigger AS $$
DECLARE
    p               loan_product%ROWTYPE;
    v_birth         DATE;
    v_client_person INT;
    v_registered    DATE;
    v_emp_person    INT;
    v_hired         DATE;
    v_fired         DATE;
    v_max_rate      NUMERIC;
    v_acc_client    INT;
    v_acc_type      VARCHAR;
BEGIN
    -- при UPDATE проверяем заново только если менялись существенные поля
    -- (смена статуса не должна упираться, например, в увольнение сотрудника)
    IF TG_OP = 'UPDATE' AND
       (NEW.client_id, NEW.employee_id, NEW.product_id, NEW.account_id,
        NEW.amount, NEW.rate, NEW.term_months, NEW.issue_date)
       IS NOT DISTINCT FROM
       (OLD.client_id, OLD.employee_id, OLD.product_id, OLD.account_id,
        OLD.amount, OLD.rate, OLD.term_months, OLD.issue_date) THEN
        RETURN NEW;
    END IF;

    SELECT * INTO p FROM loan_product WHERE product_id = NEW.product_id;

    SELECT pr.birth_date, pr.person_id, c.registered_at
      INTO v_birth, v_client_person, v_registered
      FROM client c JOIN person pr ON pr.person_id = c.person_id
     WHERE c.client_id = NEW.client_id;

    SELECT e.person_id, e.hired_at, e.fired_at
      INTO v_emp_person, v_hired, v_fired
      FROM employee e WHERE e.employee_id = NEW.employee_id;

    -- возраст на дату выдачи
    IF EXTRACT(YEAR FROM age(NEW.issue_date, v_birth)) < p.min_age THEN
        RAISE EXCEPTION 'Возраст клиента меньше % лет, выдача невозможна', p.min_age;
    END IF;

    -- срок по справочнику
    IF NEW.term_months < p.min_term_months OR NEW.term_months > p.max_term_months THEN
        RAISE EXCEPTION 'Срок % мес. вне допустимого диапазона % - % мес.',
            NEW.term_months, p.min_term_months, p.max_term_months;
    END IF;

    -- ставка не выше предельной, действовавшей на дату договора
    SELECT r.max_rate INTO v_max_rate
      FROM product_rate r
     WHERE r.product_id = NEW.product_id
       AND r.valid_from <= NEW.issue_date
       AND (r.valid_to IS NULL OR r.valid_to > NEW.issue_date);
    IF v_max_rate IS NULL THEN
        RAISE EXCEPTION 'Для продукта % нет действующей ставки на %', NEW.product_id, NEW.issue_date;
    END IF;
    IF NEW.rate > v_max_rate THEN
        RAISE EXCEPTION 'Ставка % выше предельной % на дату %', NEW.rate, v_max_rate, NEW.issue_date;
    END IF;

    -- сотрудник не оформляет кредит самому себе
    IF v_emp_person = v_client_person THEN
        RAISE EXCEPTION 'Сотрудник не может оформить кредит самому себе';
    END IF;

    -- сотрудник работает в банке на дату договора
    IF v_hired > NEW.issue_date OR (v_fired IS NOT NULL AND v_fired <= NEW.issue_date) THEN
        RAISE EXCEPTION 'Сотрудник % не работал в банке на дату %', NEW.employee_id, NEW.issue_date;
    END IF;

    -- нельзя взять кредит до регистрации в банке
    IF NEW.issue_date < v_registered THEN
        RAISE EXCEPTION 'Дата договора % раньше даты регистрации клиента %', NEW.issue_date, v_registered;
    END IF;

    -- счёт зачисления принадлежит этому клиенту
    SELECT a.client_id, a.account_type INTO v_acc_client, v_acc_type
      FROM account a WHERE a.account_id = NEW.account_id;
    IF v_acc_type IS DISTINCT FROM 'client' OR v_acc_client IS DISTINCT FROM NEW.client_id THEN
        RAISE EXCEPTION 'Счёт % не принадлежит клиенту %', NEW.account_id, NEW.client_id;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_loan_rules ON loan;
CREATE TRIGGER trg_loan_rules
BEFORE INSERT OR UPDATE ON loan
FOR EACH ROW EXECUTE FUNCTION check_loan_rules();

-- =====================================================================
-- 2. Триггер: клиентом может стать только совершеннолетний
-- =====================================================================
CREATE OR REPLACE FUNCTION check_client_adult() RETURNS trigger AS $$
DECLARE
    v_birth DATE;
BEGIN
    SELECT birth_date INTO v_birth FROM person WHERE person_id = NEW.person_id;
    IF EXTRACT(YEAR FROM age(NEW.registered_at, v_birth)) < 18 THEN
        RAISE EXCEPTION 'Клиентом банка может быть только совершеннолетний';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_client_adult ON client;
CREATE TRIGGER trg_client_adult
BEFORE INSERT OR UPDATE ON client
FOR EACH ROW EXECUTE FUNCTION check_client_adult();

-- =====================================================================
-- 3. Журнал проводок: единый механизм изменения балансов
--    а) проводки только добавляются
--    б) каждая проводка меняет баланс счёта (CHECK не даст уйти в минус)
--    в) сумма проводок операции должна быть равна нулю (проверка в конце транзакции)
-- =====================================================================
CREATE OR REPLACE FUNCTION prevent_ledger_change() RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'Проводки нельзя изменять или удалять, создайте корректирующую операцию';
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_ledger_immutable ON ledger_entry;
CREATE TRIGGER trg_ledger_immutable
BEFORE UPDATE OR DELETE ON ledger_entry
FOR EACH ROW EXECUTE FUNCTION prevent_ledger_change();

CREATE OR REPLACE FUNCTION apply_ledger_entry() RETURNS trigger AS $$
BEGIN
    UPDATE account SET balance = balance + NEW.amount_delta
     WHERE account_id = NEW.account_id;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_ledger_apply ON ledger_entry;
CREATE TRIGGER trg_ledger_apply
AFTER INSERT ON ledger_entry
FOR EACH ROW EXECUTE FUNCTION apply_ledger_entry();

CREATE OR REPLACE FUNCTION check_operation_balanced() RETURNS trigger AS $$
DECLARE
    v_sum NUMERIC;
BEGIN
    SELECT SUM(amount_delta) INTO v_sum FROM ledger_entry WHERE operation_id = NEW.operation_id;
    IF v_sum <> 0 THEN
        RAISE EXCEPTION 'Сумма проводок операции % равна %, а должна быть 0', NEW.operation_id, v_sum;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_operation_balanced ON ledger_entry;
CREATE CONSTRAINT TRIGGER trg_operation_balanced
AFTER INSERT ON ledger_entry
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_operation_balanced();

-- =====================================================================
-- 4. Аудит: договоры и счета (тип операции, время, старые и новые данные)
-- =====================================================================
CREATE OR REPLACE FUNCTION audit_row() RETURNS trigger AS $$
DECLARE
    v_old JSONB;
    v_new JSONB;
BEGIN
    IF TG_OP <> 'INSERT' THEN v_old := to_jsonb(OLD); END IF;
    IF TG_OP <> 'DELETE' THEN v_new := to_jsonb(NEW); END IF;
    IF TG_OP = 'UPDATE' AND v_old = v_new THEN
        RETURN NULL;
    END IF;
    INSERT INTO audit_log (table_name, operation, row_id, old_data, new_data)
    VALUES (TG_TABLE_NAME, TG_OP, COALESCE(v_new, v_old) ->> TG_ARGV[0], v_old, v_new);
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_audit_loan ON loan;
CREATE TRIGGER trg_audit_loan
AFTER INSERT OR UPDATE OR DELETE ON loan
FOR EACH ROW EXECUTE FUNCTION audit_row('loan_id');

DROP TRIGGER IF EXISTS trg_audit_account ON account;
CREATE TRIGGER trg_audit_account
AFTER INSERT OR UPDATE OR DELETE ON account
FOR EACH ROW EXECUTE FUNCTION audit_row('account_id');

-- =====================================================================
-- 5. Функция: построение графика платежей
--    сумма * (1 + ставка/100 * годы), поровну на месяцы
-- =====================================================================
CREATE OR REPLACE FUNCTION generate_schedule(p_loan_id INT) RETURNS VOID AS $$
    INSERT INTO payment_schedule (loan_id, payment_no, due_date, amount_due)
    SELECT l.loan_id,
           n,
           (l.issue_date + make_interval(months => n))::date,
           ROUND(l.amount * (1 + l.rate / 100 * l.term_months / 12.0) / l.term_months, 2)
      FROM loan l, generate_series(1, l.term_months) AS n
     WHERE l.loan_id = p_loan_id;
$$ LANGUAGE sql;

-- =====================================================================
-- 6. Бизнес-операция 1: выдача кредита (атомарно)
--    договор -> график -> остаток -> операция и проводки (банк -> клиент)
--    Любая ошибка откатывает всё. Возвращает номер договора.
-- =====================================================================
CREATE OR REPLACE FUNCTION issue_loan(
    p_client_id   INT,
    p_employee_id INT,
    p_product_id  INT,
    p_account_id  INT,
    p_amount      NUMERIC,
    p_rate        NUMERIC,
    p_term_months INT,
    p_issue_date  DATE DEFAULT CURRENT_DATE
) RETURNS INT AS $$
DECLARE
    v_loan_id INT;
    v_op      BIGINT;
    v_bank    INT;
BEGIN
    INSERT INTO loan (client_id, employee_id, product_id, account_id,
                      amount, rate, term_months, issue_date)
    VALUES (p_client_id, p_employee_id, p_product_id, p_account_id,
            p_amount, p_rate, p_term_months, p_issue_date)
    RETURNING loan_id INTO v_loan_id;

    PERFORM generate_schedule(v_loan_id);

    INSERT INTO loan_balance (loan_id, total_due)
    SELECT v_loan_id, SUM(amount_due) FROM payment_schedule WHERE loan_id = v_loan_id;

    SELECT account_id INTO v_bank FROM account
     WHERE account_type = 'bank' ORDER BY account_id LIMIT 1;

    INSERT INTO bank_operation (operation_type, employee_id, created_at, note)
    VALUES ('loan_disbursement', p_employee_id, p_issue_date::timestamptz,
            'Выдача по договору ' || v_loan_id)
    RETURNING operation_id INTO v_op;

    INSERT INTO ledger_entry (operation_id, account_id, amount_delta)
    VALUES (v_op, v_bank, -p_amount),
           (v_op, p_account_id, p_amount);

    RETURN v_loan_id;
EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'Выдача кредита отклонена: %', SQLERRM;
END;
$$ LANGUAGE plpgsql;

-- =====================================================================
-- 7. Бизнес-операция 2: платёж по договору (атомарно)
--    Платёж идёт в ближайший неоплаченный пункт графика, допускается
--    частичная оплата, но не больше остатка по этому пункту.
--    Блокировка строки loan_balance защищает от одновременных платежей
--    по одному договору.
-- =====================================================================
CREATE OR REPLACE PROCEDURE make_payment(
    p_loan_id INT,
    p_amount  NUMERIC,
    p_paid_at DATE DEFAULT CURRENT_DATE
)
LANGUAGE plpgsql AS $$
DECLARE
    v_total      NUMERIC;
    v_paid       NUMERIC;
    v_schedule   INT;
    v_remaining  NUMERIC;
    v_client_acc INT;
    v_bank       INT;
    v_op         BIGINT;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'Сумма платежа должна быть больше 0';
    END IF;

    SELECT total_due, paid INTO v_total, v_paid
      FROM loan_balance WHERE loan_id = p_loan_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Договор % не найден', p_loan_id;
    END IF;
    IF v_paid >= v_total THEN
        RAISE EXCEPTION 'Договор % уже погашен, платежи не принимаются', p_loan_id;
    END IF;

    SELECT schedule_id, remaining INTO v_schedule, v_remaining
      FROM v_schedule_status
     WHERE loan_id = p_loan_id AND remaining > 0
     ORDER BY payment_no LIMIT 1;
    IF p_amount > v_remaining THEN
        RAISE EXCEPTION 'Платёж % больше остатка % по ближайшему пункту графика', p_amount, v_remaining;
    END IF;

    SELECT account_id INTO v_client_acc FROM loan WHERE loan_id = p_loan_id;
    SELECT account_id INTO v_bank FROM account
     WHERE account_type = 'bank' ORDER BY account_id LIMIT 1;

    INSERT INTO bank_operation (operation_type, created_at, note)
    VALUES ('loan_payment', p_paid_at::timestamptz, 'Платёж по договору ' || p_loan_id)
    RETURNING operation_id INTO v_op;

    BEGIN
        INSERT INTO ledger_entry (operation_id, account_id, amount_delta)
        VALUES (v_op, v_client_acc, -p_amount),
               (v_op, v_bank, p_amount);
    EXCEPTION WHEN check_violation THEN
        RAISE EXCEPTION 'Недостаточно средств на счёте клиента для платежа %', p_amount;
    END;

    INSERT INTO payment (schedule_id, operation_id, paid_at, amount)
    VALUES (v_schedule, v_op, p_paid_at, p_amount);

    UPDATE loan_balance SET paid = paid + p_amount WHERE loan_id = p_loan_id;

    IF v_paid + p_amount >= v_total THEN
        UPDATE loan SET status = 'closed' WHERE loan_id = p_loan_id;
    ELSIF NOT EXISTS (
        SELECT 1 FROM v_schedule_status
         WHERE loan_id = p_loan_id AND due_date < p_paid_at AND remaining > 0
    ) THEN
        UPDATE loan SET status = 'active' WHERE loan_id = p_loan_id AND status = 'overdue';
    END IF;
END;
$$;

-- =====================================================================
-- 8. Функция: пометить договоры с просрочкой (возвращает их число)
-- =====================================================================
CREATE OR REPLACE FUNCTION mark_overdue_loans(p_today DATE DEFAULT CURRENT_DATE)
RETURNS INT AS $$
DECLARE
    v_count INT;
BEGIN
    WITH upd AS (
        UPDATE loan l SET status = 'overdue'
         WHERE l.status = 'active'
           AND EXISTS (SELECT 1 FROM v_schedule_status v
                        WHERE v.loan_id = l.loan_id
                          AND v.due_date < p_today
                          AND v.remaining > 0)
        RETURNING 1
    )
    SELECT COUNT(*) INTO v_count FROM upd;
    RETURN v_count;
END;
$$ LANGUAGE plpgsql;
