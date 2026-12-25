CREATE OR REPLACE FUNCTION apply_ledger_entry() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    UPDATE account SET balance = balance + NEW.amount_delta
     WHERE account_id = NEW.account_id;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_ledger_apply AFTER INSERT ON ledger_entry FOR EACH ROW EXECUTE FUNCTION apply_ledger_entry();

CREATE OR REPLACE FUNCTION prevent_ledger_change() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    RAISE EXCEPTION 'Проводки нельзя изменять или удалять, создайте корректирующую операцию';
END;
$$;

CREATE TRIGGER trg_ledger_immutable BEFORE DELETE OR UPDATE ON ledger_entry FOR EACH ROW EXECUTE FUNCTION prevent_ledger_change();

CREATE OR REPLACE FUNCTION check_operation_complete() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE n INT; s NUMERIC;
BEGIN
 SELECT COUNT(*),COALESCE(SUM(amount_delta),0) INTO n,s FROM ledger_entry WHERE operation_id=NEW.operation_id;
 IF n<2 OR s<>0 THEN RAISE EXCEPTION 'Операция % должна иметь минимум две сбалансированные проводки',NEW.operation_id; END IF;
 RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER trg_operation_complete AFTER INSERT ON bank_operation DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_operation_complete();

CREATE OR REPLACE FUNCTION check_operation_balanced() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_sum NUMERIC;
BEGIN
    SELECT SUM(amount_delta) INTO v_sum FROM ledger_entry WHERE operation_id = NEW.operation_id;
    IF v_sum <> 0 THEN
        RAISE EXCEPTION 'Сумма проводок операции % равна %, а должна быть 0', NEW.operation_id, v_sum;
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER trg_operation_balanced AFTER INSERT ON ledger_entry DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_operation_balanced();

CREATE OR REPLACE FUNCTION check_application() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE a account%ROWTYPE; b DATE; r DATE; p loan_product%ROWTYPE;
BEGIN
 SELECT * INTO a FROM account WHERE account_id=NEW.account_id;
 SELECT pr.birth_date,c.registered_at INTO b,r FROM client c JOIN person pr USING(person_id)
 WHERE client_id=a.client_id;
 SELECT * INTO p FROM loan_product WHERE product_id=NEW.product_id;
 IF a.account_type IS DISTINCT FROM 'client'
    OR a.opened_at>NEW.created_at THEN RAISE EXCEPTION 'Счёт не принадлежит клиенту или ещё не открыт'; END IF;
 IF NEW.created_at<r OR EXTRACT(YEAR FROM age(NEW.created_at,b))<p.min_age THEN
    RAISE EXCEPTION 'Дата или возраст клиента не соответствуют продукту'; END IF;
 IF NEW.term_months NOT BETWEEN p.min_term_months AND p.max_term_months THEN
    RAISE EXCEPTION 'Недопустимый срок продукта'; END IF;
 IF TG_OP='UPDATE' AND OLD.status<>'new' AND NEW IS DISTINCT FROM OLD THEN
    RAISE EXCEPTION 'Решение по заявке уже принято'; END IF;
 RETURN NEW;
END $$;

CREATE TRIGGER trg_application BEFORE INSERT OR UPDATE ON loan_application FOR EACH ROW EXECUTE FUNCTION check_application();

CREATE OR REPLACE FUNCTION check_product_limits() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE kind text;
BEGIN
    IF NEW.created_at < DATE '2026-12-24' THEN
        RETURN NEW;
    END IF;
    IF NEW.status = 'rejected' THEN
        IF nullif(btrim(NEW.rejection_reason), '') IS NULL THEN
            RAISE EXCEPTION 'Укажите причину отказа';
        END IF;
        RETURN NEW;
    END IF;
    SELECT product_type INTO kind FROM loan_product WHERE product_id = NEW.product_id;
    IF kind = 'installment' AND NEW.amount > 300000 THEN
        RAISE EXCEPTION 'Сумма рассрочки не может превышать 300 000 ₽';
    END IF;
    IF kind = 'mortgage' AND EXISTS (
        SELECT 1 FROM client c JOIN person p USING (person_id)
        WHERE c.client_id = (SELECT client_id FROM account WHERE account_id=NEW.account_id)
          AND EXTRACT(YEAR FROM age(NEW.created_at, p.birth_date)) > 55
    ) THEN
        RAISE EXCEPTION 'Ипотека недоступна клиентам старше 55 лет';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_product_limits BEFORE INSERT OR UPDATE ON loan_application FOR EACH ROW EXECUTE FUNCTION check_product_limits();

CREATE OR REPLACE FUNCTION check_approved_application() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE a loan_application%ROWTYPE;
BEGIN
    IF TG_OP='UPDATE' THEN
        IF (NEW.loan_id,NEW.application_id,NEW.issue_date,NEW.rate)
           IS DISTINCT FROM (OLD.loan_id,OLD.application_id,OLD.issue_date,OLD.rate) THEN
            RAISE EXCEPTION 'Номер, заявка, ставка и дата договора неизменяемы';
        END IF;
        RETURN NEW;
    END IF;
    SELECT * INTO a FROM loan_application WHERE application_id=NEW.application_id FOR UPDATE;
    IF a.status IS DISTINCT FROM 'approved' OR NEW.issue_date<a.decided_at THEN
        RAISE EXCEPTION 'Договор не соответствует одобренной заявке';
    END IF;
    IF NEW.rate < 0 OR (EXISTS(SELECT FROM loan_product WHERE product_id=a.product_id
        AND product_type='installment') AND NEW.rate<>0) THEN
        RAISE EXCEPTION 'Ставка рассрочки должна быть нулевой';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_approved_application BEFORE INSERT OR UPDATE ON loan FOR EACH ROW EXECUTE FUNCTION check_approved_application();

CREATE OR REPLACE FUNCTION check_loan_rules() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    req v_application%ROWTYPE;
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
    IF TG_OP='UPDATE' THEN RETURN NEW; END IF;
    SELECT * INTO req FROM v_application WHERE application_id=NEW.application_id;
    IF req.status IS DISTINCT FROM 'approved' THEN RAISE EXCEPTION 'Требуется одобренная заявка'; END IF;

    SELECT * INTO p FROM loan_product WHERE product_id = req.product_id;

    SELECT pr.birth_date, pr.person_id, c.registered_at
      INTO v_birth, v_client_person, v_registered
      FROM client c JOIN person pr ON pr.person_id = c.person_id
     WHERE c.client_id = req.client_id;

    SELECT e.person_id, e.hired_at, e.fired_at
      INTO v_emp_person, v_hired, v_fired
      FROM employee e WHERE e.employee_id = req.decided_by;

    IF EXTRACT(YEAR FROM age(NEW.issue_date, v_birth)) < p.min_age THEN
        RAISE EXCEPTION 'Возраст клиента меньше % лет, выдача невозможна', p.min_age;
    END IF;

    IF req.term_months < p.min_term_months OR req.term_months > p.max_term_months THEN
        RAISE EXCEPTION 'Срок % мес. вне допустимого диапазона % - % мес.',
            req.term_months, p.min_term_months, p.max_term_months;
    END IF;

    SELECT r.max_rate INTO v_max_rate
      FROM product_rate r
     WHERE r.product_id = req.product_id
       AND r.valid_from <= NEW.issue_date
       AND (r.valid_to IS NULL OR r.valid_to > NEW.issue_date);
    IF v_max_rate IS NULL THEN
        RAISE EXCEPTION 'Для продукта % нет действующей ставки на %', req.product_id, NEW.issue_date;
    END IF;
    IF NEW.rate > v_max_rate THEN
        RAISE EXCEPTION 'Ставка % выше предельной % на дату %', NEW.rate, v_max_rate, NEW.issue_date;
    END IF;

    IF v_emp_person = v_client_person THEN
        RAISE EXCEPTION 'Сотрудник не может оформить кредит самому себе';
    END IF;

    IF v_hired > NEW.issue_date OR (v_fired IS NOT NULL AND v_fired <= NEW.issue_date) THEN
        RAISE EXCEPTION 'Сотрудник % не работал в банке на дату %', req.decided_by, NEW.issue_date;
    END IF;

    IF NEW.issue_date < v_registered THEN
        RAISE EXCEPTION 'Дата договора % раньше даты регистрации клиента %', NEW.issue_date, v_registered;
    END IF;

    SELECT a.client_id, a.account_type INTO v_acc_client, v_acc_type
      FROM account a WHERE a.account_id = req.account_id;
    IF v_acc_type IS DISTINCT FROM 'client' OR v_acc_client IS DISTINCT FROM req.client_id THEN
        RAISE EXCEPTION 'Счёт % не принадлежит клиенту %', req.account_id, req.client_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_loan_rules BEFORE INSERT OR UPDATE ON loan FOR EACH ROW EXECUTE FUNCTION check_loan_rules();

CREATE OR REPLACE FUNCTION check_client_adult() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_birth DATE;
BEGIN
    SELECT birth_date INTO v_birth FROM person WHERE person_id = NEW.person_id;
    IF EXTRACT(YEAR FROM age(NEW.registered_at, v_birth)) < 18 THEN
        RAISE EXCEPTION 'Клиентом банка может быть только совершеннолетний';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_client_adult BEFORE INSERT OR UPDATE ON client FOR EACH ROW EXECUTE FUNCTION check_client_adult();

CREATE OR REPLACE FUNCTION protect_account_owner() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF NEW.client_id IS DISTINCT FROM OLD.client_id OR NEW.account_type <> OLD.account_type THEN
        RAISE EXCEPTION 'Владелец и тип счёта неизменяемы';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_account_owner BEFORE UPDATE OF client_id, account_type ON account FOR EACH ROW EXECUTE FUNCTION protect_account_owner();

CREATE OR REPLACE FUNCTION audit_row() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE o JSONB; n JSONB;
BEGIN
 IF TG_OP<>'INSERT' THEN o:=to_jsonb(OLD); END IF;
 IF TG_OP<>'DELETE' THEN n:=to_jsonb(NEW); END IF;
 IF TG_OP='UPDATE' AND o=n THEN RETURN NULL; END IF;
 INSERT INTO audit_log(table_name,operation,row_id,old_data,new_data,changed_by)
 VALUES(TG_TABLE_NAME,TG_OP,COALESCE(n,o)->>TG_ARGV[0],o,n,
 COALESCE(NULLIF(current_setting('app.actor',true),''),session_user));
 RETURN NULL;
END $$;

CREATE TRIGGER trg_audit_account AFTER INSERT OR DELETE OR UPDATE ON account FOR EACH ROW EXECUTE FUNCTION audit_row('account_id');

CREATE TRIGGER trg_audit_loan AFTER INSERT OR DELETE OR UPDATE ON loan FOR EACH ROW EXECUTE FUNCTION audit_row('loan_id');
