--
-- PostgreSQL database dump
--

\restrict yZxdmLIOJjYHcHeKgYQecFnLqspEntwmkkagbWw7Xk8HyfFHFwZqlQvuGvRveyt

-- Dumped from database version 18.6 (Postgres.app)
-- Dumped by pg_dump version 18.6 (Postgres.app)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'bank-course-v4';


--
-- Name: btree_gist; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;


--
-- Name: EXTENSION btree_gist; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION btree_gist IS 'support for indexing common datatypes in GiST';


--
-- Name: accrue_penalties(date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.accrue_penalties(p_on date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE n INT;
BEGIN
 WITH due AS (
 SELECT s.schedule_id, s.amount_due-COALESCE(SUM(p.amount) FILTER(WHERE p.paid_at<=p_on),0) remaining
 FROM payment_schedule s LEFT JOIN payment p USING(schedule_id)
 WHERE s.due_date<p_on GROUP BY s.schedule_id
 ), ins AS (
 INSERT INTO penalty(schedule_id,accrued_on,amount)
 SELECT schedule_id,p_on,ROUND(remaining*0.001,2) FROM due WHERE ROUND(remaining*0.001,2)>0
 ON CONFLICT(schedule_id,accrued_on) DO NOTHING RETURNING 1)
 SELECT COUNT(*) INTO n FROM ins; RETURN n;
END $$;


--
-- Name: apply_ledger_entry(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.apply_ledger_entry() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    UPDATE account SET balance = balance + NEW.amount_delta
     WHERE account_id = NEW.account_id;
    RETURN NULL;
END;
$$;


--
-- Name: audit_row(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.audit_row() RETURNS trigger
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


--
-- Name: auth_credentials(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.auth_credentials(p_email text) RETURNS TABLE(user_id bigint, password_hash text, role character varying, client_id integer, employee_id integer, email character varying)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT u.user_id,u.password_hash,u.role,u.client_id,u.employee_id,u.email
    FROM app_user u LEFT JOIN employee e USING(employee_id)
    WHERE u.email=lower(p_email) AND (u.role<>'manager' OR
      (e.hired_at<=current_date AND (e.fired_at IS NULL OR e.fired_at>current_date)));
$$;


--
-- Name: auth_register(text, text, text, text, text, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.auth_register(p_email text, p_hash text, p_name text, p_passport text, p_phone text, p_birth date) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE new_client integer; new_user bigint;
BEGIN
    new_client := create_client(p_name,p_passport,p_phone,p_birth,current_date);
    INSERT INTO app_user(email,password_hash,role,client_id)
    VALUES(lower(p_email),p_hash,'client',new_client) RETURNING user_id INTO new_user;
    RETURN new_user;
END $$;


--
-- Name: auth_session_create(bigint, text, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.auth_session_create(p_user bigint, p_hash text, p_expiry timestamp with time zone) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    DELETE FROM app_session WHERE expires_at<=current_timestamp;
    INSERT INTO app_session(token_hash,user_id,expires_at) VALUES(p_hash,p_user,p_expiry);
END $$;


--
-- Name: auth_session_revoke(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.auth_session_revoke(p_hash text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    DELETE FROM app_session WHERE token_hash=p_hash;
$$;


--
-- Name: auth_session_user(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.auth_session_user(p_hash text) RETURNS TABLE(user_id bigint, role character varying, client_id integer, employee_id integer, email character varying)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT u.user_id,u.role,u.client_id,u.employee_id,u.email FROM app_session s
    JOIN app_user u USING(user_id) LEFT JOIN employee e USING(employee_id)
    WHERE s.token_hash=p_hash AND s.expires_at>current_timestamp AND (u.role<>'manager' OR
      (e.hired_at<=current_date AND (e.fired_at IS NULL OR e.fired_at>current_date)));
$$;


--
-- Name: check_application(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_application() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE a account%ROWTYPE; b DATE; r DATE; p loan_product%ROWTYPE;
BEGIN
 SELECT * INTO a FROM account WHERE account_id=NEW.account_id;
 SELECT pr.birth_date,c.registered_at INTO b,r FROM client c JOIN person pr USING(person_id)
 WHERE client_id=NEW.client_id;
 SELECT * INTO p FROM loan_product WHERE product_id=NEW.product_id;
 IF a.client_id IS DISTINCT FROM NEW.client_id OR a.account_type IS DISTINCT FROM 'client'
    OR a.opened_at>NEW.created_at THEN RAISE EXCEPTION 'Счёт не принадлежит клиенту или ещё не открыт'; END IF;
 IF NEW.created_at<r OR EXTRACT(YEAR FROM age(NEW.created_at,b))<p.min_age THEN
    RAISE EXCEPTION 'Дата или возраст клиента не соответствуют продукту'; END IF;
 IF NEW.term_months NOT BETWEEN p.min_term_months AND p.max_term_months THEN
    RAISE EXCEPTION 'Недопустимый срок продукта'; END IF;
 IF TG_OP='UPDATE' AND OLD.status<>'new' AND NEW IS DISTINCT FROM OLD THEN
    RAISE EXCEPTION 'Решение по заявке уже принято'; END IF;
 RETURN NEW;
END $$;


--
-- Name: check_approved_application(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_approved_application() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE a loan_application%ROWTYPE;
BEGIN
 IF TG_OP='UPDATE' AND NEW.loan_id<>OLD.loan_id THEN RAISE EXCEPTION 'Номер договора неизменяем'; END IF;
 SELECT * INTO a FROM loan_application WHERE application_id=NEW.application_id;
 IF a.status IS DISTINCT FROM 'approved'
 OR (NEW.client_id,NEW.product_id,NEW.account_id,NEW.amount,NEW.term_months,NEW.employee_id)
    IS DISTINCT FROM (a.client_id,a.product_id,a.account_id,a.amount,a.term_months,a.decided_by)
 OR NEW.issue_date<a.decided_at THEN RAISE EXCEPTION 'Договор не соответствует одобренной заявке'; END IF;
 IF NEW.rate<0 OR (EXISTS(SELECT 1 FROM loan_product WHERE product_id=NEW.product_id
    AND product_type='installment') AND NEW.rate<>0) THEN RAISE EXCEPTION 'Ставка рассрочки должна быть нулевой'; END IF;
 RETURN NEW;
END $$;


--
-- Name: check_client_adult(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_client_adult() RETURNS trigger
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


--
-- Name: check_loan_rules(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_loan_rules() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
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
$$;


--
-- Name: check_operation_balanced(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_operation_balanced() RETURNS trigger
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


--
-- Name: check_operation_complete(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_operation_complete() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE n INT; s NUMERIC;
BEGIN
 SELECT COUNT(*),COALESCE(SUM(amount_delta),0) INTO n,s FROM ledger_entry WHERE operation_id=NEW.operation_id;
 IF n<2 OR s<>0 THEN RAISE EXCEPTION 'Операция % должна иметь минимум две сбалансированные проводки',NEW.operation_id; END IF;
 RETURN NULL;
END $$;


--
-- Name: check_product_limits(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_product_limits() RETURNS trigger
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
        WHERE c.client_id = NEW.client_id
          AND EXTRACT(YEAR FROM age(NEW.created_at, p.birth_date)) > 55
    ) THEN
        RAISE EXCEPTION 'Ипотека недоступна клиентам старше 55 лет';
    END IF;
    RETURN NEW;
END $$;


--
-- Name: create_client(text, text, text, date, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_client(p_name text, p_passport text, p_phone text, p_birth date, p_registered date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE person INT; id INT;
BEGIN
 IF length(trim(p_name))=0 OR length(trim(p_passport))=0 THEN RAISE EXCEPTION 'Пустые данные'; END IF;
 INSERT INTO person(full_name,passport,phone,birth_date) VALUES(p_name,p_passport,p_phone,p_birth) RETURNING person_id INTO person;
 INSERT INTO client(person_id,registered_at) VALUES(person,p_registered) RETURNING client_id INTO id;
 RETURN id;
END $$;


--
-- Name: decide_application(integer, integer, boolean, numeric, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.decide_application(p_id integer, p_employee integer, p_approve boolean, p_rate numeric, p_on date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE a loan_application%ROWTYPE;
BEGIN
 SELECT * INTO a FROM loan_application WHERE application_id=p_id FOR UPDATE;
 IF NOT FOUND OR a.status<>'new' THEN RAISE EXCEPTION 'Новая заявка не найдена'; END IF;
 IF NOT EXISTS(SELECT 1 FROM employee WHERE employee_id=p_employee AND hired_at<=p_on
 AND (fired_at IS NULL OR fired_at>p_on)) THEN RAISE EXCEPTION 'Сотрудник не работает на дату решения'; END IF;
 IF EXISTS(SELECT 1 FROM employee e JOIN client c USING(person_id)
 WHERE e.employee_id=p_employee AND c.client_id=a.client_id) THEN RAISE EXCEPTION 'Сотрудник не рассматривает свою заявку'; END IF;
 UPDATE loan_application SET status=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
 decided_at=p_on,decided_by=p_employee WHERE application_id=p_id;
 IF NOT p_approve THEN RETURN NULL; END IF;
 RETURN issue_loan(a.client_id,p_employee,a.product_id,a.account_id,a.amount,p_rate,a.term_months,p_on);
END $$;


--
-- Name: delete_account(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.delete_account(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 DELETE FROM account WHERE account_id=p_id AND account_type='client' AND balance=0;
 IF NOT FOUND THEN RAISE EXCEPTION 'Удаляется только пустой клиентский счёт'; END IF;
END $$;


--
-- Name: delete_application(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.delete_application(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 DELETE FROM loan_application WHERE application_id=p_id AND status='new';
 IF NOT FOUND THEN RAISE EXCEPTION 'Удаляется только новая заявка'; END IF;
END $$;


--
-- Name: delete_client(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.delete_client(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE id INT;
BEGIN
 DELETE FROM client WHERE client_id=p_id RETURNING person_id INTO id;
 IF id IS NULL THEN RAISE EXCEPTION 'Клиент не найден'; END IF;
 DELETE FROM person WHERE person_id=id AND NOT EXISTS(SELECT 1 FROM employee WHERE person_id=id);
END $$;


--
-- Name: deposit(integer, numeric, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.deposit(p_account integer, p_amount numeric, p_on date DEFAULT CURRENT_DATE) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE bank_id INT;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM account WHERE account_id=p_account AND account_type='client') THEN
    RAISE EXCEPTION 'Нужен клиентский счёт'; END IF;
 SELECT account_id INTO bank_id FROM account WHERE account_type='bank' ORDER BY account_id LIMIT 1;
 RETURN post_transfer(bank_id,p_account,p_amount,'deposit',p_on,'Учебное пополнение внешними средствами');
END $$;


--
-- Name: generate_schedule(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.generate_schedule(p_loan_id integer) RETURNS void
    LANGUAGE sql
    AS $$
 INSERT INTO payment_schedule(loan_id,payment_no,due_date,amount_due)
 SELECT l.loan_id,n,(l.issue_date+make_interval(months=>n))::date,
 CASE WHEN n=l.term_months
 THEN ROUND(l.amount*(1+l.rate/100*l.term_months/12.0),2)
      -ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2)*(l.term_months-1)
 ELSE ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2) END
 FROM loan l CROSS JOIN LATERAL generate_series(1,l.term_months) n
 WHERE l.loan_id=p_loan_id;
$$;


--
-- Name: issue_loan(integer, integer, integer, integer, numeric, numeric, integer, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_loan(p_client_id integer, p_employee_id integer, p_product_id integer, p_account_id integer, p_amount numeric, p_rate numeric, p_term_months integer, p_issue_date date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE id INT; app INT; bank_id INT;
BEGIN
 SELECT application_id INTO app FROM loan_application a WHERE a.status='approved'
 AND (a.client_id,a.decided_by,a.product_id,a.account_id,a.amount,a.term_months)
   =(p_client_id,p_employee_id,p_product_id,p_account_id,p_amount,p_term_months)
 AND a.decided_at<=p_issue_date AND NOT EXISTS(SELECT 1 FROM loan l WHERE l.application_id=a.application_id)
 ORDER BY application_id LIMIT 1 FOR UPDATE;
 IF app IS NULL THEN RAISE EXCEPTION 'Нет подходящей одобренной заявки'; END IF;
 INSERT INTO loan(application_id,client_id,employee_id,product_id,account_id,amount,rate,term_months,issue_date)
 VALUES(app,p_client_id,p_employee_id,p_product_id,p_account_id,p_amount,p_rate,p_term_months,p_issue_date)
 RETURNING loan_id INTO id;
 PERFORM generate_schedule(id);
 INSERT INTO loan_balance SELECT id,SUM(amount_due),0 FROM payment_schedule WHERE loan_id=id;
 SELECT account_id INTO bank_id FROM account WHERE account_type='bank' ORDER BY account_id LIMIT 1;
 PERFORM post_transfer(bank_id,p_account_id,p_amount,'loan_disbursement',p_issue_date,'Выдача по договору '||id,p_employee_id);
 RETURN id;
END $$;


--
-- Name: make_payment(integer, numeric, date); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.make_payment(IN p_loan_id integer, IN p_amount numeric, IN p_paid_at date DEFAULT CURRENT_DATE)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE b loan_balance%ROWTYPE; l loan%ROWTYPE; s RECORD; op BIGINT; bank_id INT;
BEGIN
 SELECT * INTO b FROM loan_balance WHERE loan_id=p_loan_id FOR UPDATE;
 IF NOT FOUND OR b.paid>=b.total_due THEN RAISE EXCEPTION 'Договор отсутствует или уже погашен'; END IF;
 SELECT * INTO l FROM loan WHERE loan_id=p_loan_id;
 IF p_paid_at<l.issue_date THEN RAISE EXCEPTION 'Платёж раньше выдачи'; END IF;
 IF EXISTS(SELECT 1 FROM payment p JOIN payment_schedule sch USING(schedule_id)
 WHERE sch.loan_id=p_loan_id AND p.paid_at>p_paid_at) THEN RAISE EXCEPTION 'Платежи вносятся хронологически'; END IF;
 SELECT * INTO s FROM v_schedule_status WHERE loan_id=p_loan_id AND remaining>0 ORDER BY payment_no LIMIT 1;
 IF p_amount IS NULL OR p_amount<=0 OR p_amount>s.remaining OR p_amount<>ROUND(p_amount,2) THEN
    RAISE EXCEPTION 'Сумма должна быть положительной и не больше остатка ближайшего пункта'; END IF;
 SELECT account_id INTO bank_id FROM account WHERE account_type='bank' ORDER BY account_id LIMIT 1;
 op:=post_transfer(l.account_id,bank_id,p_amount,'loan_payment',p_paid_at,'Платёж по договору '||p_loan_id);
 INSERT INTO payment(schedule_id,operation_id,paid_at,amount) VALUES(s.schedule_id,op,p_paid_at,p_amount);
 UPDATE loan_balance SET paid=paid+p_amount WHERE loan_id=p_loan_id;
 UPDATE loan SET status=CASE WHEN b.paid+p_amount=b.total_due THEN 'closed'
 WHEN EXISTS(SELECT 1 FROM v_schedule_status WHERE loan_id=p_loan_id AND due_date<p_paid_at AND remaining>0)
 THEN 'overdue' ELSE 'active' END WHERE loan_id=p_loan_id;
END $$;


--
-- Name: mark_overdue_loans(date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.mark_overdue_loans(p_today date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql
    AS $$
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
$$;


--
-- Name: open_account(integer, text, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.open_account(p_client integer, p_number text, p_on date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE id INT;
BEGIN
 IF p_on<(SELECT registered_at FROM client WHERE client_id=p_client) THEN RAISE EXCEPTION 'Счёт раньше регистрации'; END IF;
 INSERT INTO account(account_number,account_type,client_id,opened_at)
 VALUES(p_number,'client',p_client,p_on) RETURNING account_id INTO id;RETURN id;
END $$;


--
-- Name: post_transfer(integer, integer, numeric, text, date, text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.post_transfer(p_from integer, p_to integer, p_amount numeric, p_type text, p_on date, p_note text DEFAULT ''::text, p_employee integer DEFAULT NULL::integer) RETURNS bigint
    LANGUAGE plpgsql
    AS $$
DECLARE op BIGINT;
BEGIN
 IF p_amount IS NULL OR p_amount<=0 OR p_amount<>ROUND(p_amount,2) OR p_from=p_to THEN
    RAISE EXCEPTION 'Некорректная сумма или одинаковые счета'; END IF;
 PERFORM 1 FROM account WHERE account_id IN(p_from,p_to) ORDER BY account_id FOR UPDATE;
 IF (SELECT COUNT(*) FROM account WHERE account_id IN(p_from,p_to))<>2 THEN
    RAISE EXCEPTION 'Счёт не найден'; END IF;
 IF EXISTS(SELECT 1 FROM account WHERE account_id IN(p_from,p_to) AND opened_at>p_on) THEN
    RAISE EXCEPTION 'Операция раньше открытия счёта'; END IF;
 INSERT INTO bank_operation(operation_type,employee_id,created_at,note)
 VALUES(p_type,p_employee,p_on::timestamptz,p_note) RETURNING operation_id INTO op;
 INSERT INTO ledger_entry(operation_id,account_id,amount_delta)
 VALUES(op,p_from,-p_amount),(op,p_to,p_amount);
 RETURN op;
END $$;


--
-- Name: prevent_ledger_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prevent_ledger_change() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    RAISE EXCEPTION 'Проводки нельзя изменять или удалять, создайте корректирующую операцию';
END;
$$;


--
-- Name: refresh_analytics(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refresh_analytics() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN REFRESH MATERIALIZED VIEW mv_monthly_cashflow; END $$;


--
-- Name: reject_application(integer, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reject_application(p_id integer, p_employee integer, p_reason text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    IF nullif(btrim(p_reason), '') IS NULL OR length(btrim(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Укажите причину отказа от 1 до 500 символов';
    END IF;
    UPDATE loan_application SET rejection_reason = btrim(p_reason)
     WHERE application_id = p_id AND status = 'new';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Новая заявка не найдена';
    END IF;
    PERFORM decide_application(p_id, p_employee, false, 0, CURRENT_DATE);
END $$;


--
-- Name: repay_early(integer, numeric, date); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.repay_early(IN p_id integer, IN p_amount numeric, IN p_on date DEFAULT CURRENT_DATE)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE b loan_balance%ROWTYPE; rest NUMERIC:=p_amount; part NUMERIC;
BEGIN
 SELECT * INTO b FROM loan_balance WHERE loan_id=p_id FOR UPDATE;
 IF NOT FOUND OR p_amount IS NULL OR p_amount<=0 OR p_amount<>ROUND(p_amount,2)
 OR p_amount>b.total_due-b.paid THEN RAISE EXCEPTION 'Некорректная сумма авансового погашения'; END IF;
 WHILE rest>0 LOOP
 SELECT LEAST(remaining,rest) INTO part FROM v_schedule_status
 WHERE loan_id=p_id AND remaining>0 ORDER BY payment_no LIMIT 1;
 CALL make_payment(p_id,part,p_on); rest:=rest-part;
 END LOOP;
END $$;


--
-- Name: report_monthly(date, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.report_monthly(p_from date, p_to date) RETURNS TABLE(month date, amount numeric, previous_amount numeric, change_amount numeric)
    LANGUAGE sql STABLE
    AS $$
 WITH months AS (SELECT generate_series(date_trunc('month',p_from),date_trunc('month',p_to),interval '1 month')::date AS month),
 totals AS (SELECT date_trunc('month',paid_at)::date AS month,SUM(amount) amount FROM payment
 WHERE paid_at>=date_trunc('month',p_from)::date AND paid_at<(date_trunc('month',p_to)+interval '1 month')::date GROUP BY 1),
 series AS (SELECT m.month,COALESCE(t.amount,0) amount FROM months m LEFT JOIN totals t USING(month)),
 compared AS (SELECT *,LAG(amount) OVER(ORDER BY month) previous_amount FROM series)
 SELECT month,amount,previous_amount,amount-previous_amount FROM compared ORDER BY month;
$$;


--
-- Name: report_portfolio(date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.report_portfolio(p_as_of date) RETURNS TABLE(product_id integer, title character varying, contracts bigint, principal numeric, remaining numeric, overdue_contracts bigint, overdue_share numeric)
    LANGUAGE sql STABLE
    AS $$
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


--
-- Name: run_daily(date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.run_daily(p_on date DEFAULT CURRENT_DATE) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE lrec RECORD; srec RECORD; remaining_cash NUMERIC; failures INT:=0; payments INT:=0; pen INT; overdue INT;
BEGIN
 FOR lrec IN SELECT DISTINCT l.loan_id,l.account_id FROM loan l JOIN v_schedule_status v USING(loan_id)
 WHERE l.status<>'closed' AND v.due_date<=p_on AND v.remaining>0 ORDER BY l.loan_id LOOP
 BEGIN
  SELECT balance INTO remaining_cash FROM account WHERE account_id=lrec.account_id;
  FOR srec IN SELECT v.loan_id,v.remaining FROM v_schedule_status v
      WHERE v.loan_id=lrec.loan_id AND v.due_date<=p_on AND v.remaining>0 ORDER BY payment_no LOOP
   IF remaining_cash>=srec.remaining THEN CALL make_payment(srec.loan_id,srec.remaining,p_on);
     remaining_cash:=remaining_cash-srec.remaining;payments:=payments+1; ELSE EXIT; END IF;
  END LOOP;
 EXCEPTION WHEN OTHERS THEN failures:=failures+1;
 END;
 END LOOP;
 overdue:=mark_overdue_loans(p_on); pen:=accrue_penalties(p_on);
 RETURN jsonb_build_object('payments',payments,'overdue',overdue,'penalties',pen,'failed_loans',failures);
END $$;


--
-- Name: submit_application(integer, integer, integer, numeric, integer, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.submit_application(p_client integer, p_product integer, p_account integer, p_amount numeric, p_term integer, p_on date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE id INT;
BEGIN
 INSERT INTO loan_application(client_id,product_id,account_id,amount,term_months,created_at)
 VALUES(p_client,p_product,p_account,p_amount,p_term,p_on) RETURNING application_id INTO id;
 RETURN id;
END $$;


--
-- Name: transfer(integer, integer, numeric, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.transfer(p_from integer, p_to integer, p_amount numeric, p_on date DEFAULT CURRENT_DATE) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 IF (SELECT COUNT(*) FROM account WHERE account_id IN(p_from,p_to) AND account_type='client')<>2 THEN
    RAISE EXCEPTION 'Перевод допускается между разными клиентскими счетами'; END IF;
 RETURN post_transfer(p_from,p_to,p_amount,'transfer',p_on,'Перевод между клиентскими счетами');
END $$;


--
-- Name: update_account(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_account(p_id integer, p_number text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 UPDATE account SET account_number=p_number WHERE account_id=p_id AND account_type='client';
 IF NOT FOUND THEN RAISE EXCEPTION 'Клиентский счёт не найден'; END IF;
END $$;


--
-- Name: update_application(integer, numeric, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_application(p_id integer, p_amount numeric, p_term integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 UPDATE loan_application SET amount=p_amount,term_months=p_term WHERE application_id=p_id AND status='new';
 IF NOT FOUND THEN RAISE EXCEPTION 'Новая заявка не найдена'; END IF;
END $$;


--
-- Name: update_client(integer, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_client(p_id integer, p_name text, p_phone text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 UPDATE person SET full_name=p_name,phone=p_phone WHERE person_id=(SELECT person_id FROM client WHERE client_id=p_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'Клиент не найден'; END IF;
END $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: account; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account (
    account_id integer NOT NULL,
    account_number character varying(20) NOT NULL,
    account_type character varying(10) NOT NULL,
    client_id integer,
    balance numeric(14,2) DEFAULT 0 NOT NULL,
    opened_at date DEFAULT CURRENT_DATE NOT NULL,
    CONSTRAINT account_account_type_check CHECK (((account_type)::text = ANY ((ARRAY['client'::character varying, 'bank'::character varying])::text[]))),
    CONSTRAINT account_check CHECK (((((account_type)::text = 'client'::text) AND (client_id IS NOT NULL)) OR (((account_type)::text = 'bank'::text) AND (client_id IS NULL)))),
    CONSTRAINT account_check1 CHECK ((((account_type)::text = 'bank'::text) OR (balance >= (0)::numeric)))
);


--
-- Name: account_account_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.account_account_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: account_account_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.account_account_id_seq OWNED BY public.account.account_id;


--
-- Name: app_session; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.app_session (
    token_hash character(64) NOT NULL,
    user_id bigint NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    CONSTRAINT app_session_check CHECK ((expires_at > created_at))
);


--
-- Name: app_user; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.app_user (
    user_id bigint NOT NULL,
    email character varying(254) NOT NULL,
    password_hash text NOT NULL,
    role character varying(10) NOT NULL,
    client_id integer,
    employee_id integer,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT app_user_check CHECK (((((role)::text = 'client'::text) AND (client_id IS NOT NULL) AND (employee_id IS NULL)) OR (((role)::text = 'manager'::text) AND (employee_id IS NOT NULL) AND (client_id IS NULL)) OR (((role)::text = ANY ((ARRAY['admin'::character varying, 'auditor'::character varying])::text[])) AND (client_id IS NULL) AND (employee_id IS NULL)))),
    CONSTRAINT app_user_email_check CHECK ((((email)::text = lower((email)::text)) AND (POSITION(('@'::text) IN (email)) > 1))),
    CONSTRAINT app_user_role_check CHECK (((role)::text = ANY ((ARRAY['client'::character varying, 'manager'::character varying, 'admin'::character varying, 'auditor'::character varying])::text[])))
);


--
-- Name: app_user_user_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.app_user ALTER COLUMN user_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.app_user_user_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_log (
    audit_id bigint NOT NULL,
    table_name character varying(50) NOT NULL,
    operation character varying(10) NOT NULL,
    row_id text,
    old_data jsonb,
    new_data jsonb,
    changed_at timestamp with time zone DEFAULT now() NOT NULL,
    changed_by text DEFAULT CURRENT_USER NOT NULL,
    CONSTRAINT audit_log_operation_check CHECK (((operation)::text = ANY ((ARRAY['INSERT'::character varying, 'UPDATE'::character varying, 'DELETE'::character varying])::text[])))
);


--
-- Name: audit_log_audit_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.audit_log_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: audit_log_audit_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.audit_log_audit_id_seq OWNED BY public.audit_log.audit_id;


--
-- Name: bank_operation; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bank_operation (
    operation_id bigint NOT NULL,
    operation_type character varying(20) NOT NULL,
    employee_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    note text,
    CONSTRAINT bank_operation_operation_type_check CHECK (((operation_type)::text = ANY ((ARRAY['loan_disbursement'::character varying, 'loan_payment'::character varying, 'deposit'::character varying, 'transfer'::character varying])::text[])))
);


--
-- Name: bank_operation_operation_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.bank_operation_operation_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: bank_operation_operation_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.bank_operation_operation_id_seq OWNED BY public.bank_operation.operation_id;


--
-- Name: client; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client (
    client_id integer NOT NULL,
    person_id integer NOT NULL,
    registered_at date DEFAULT CURRENT_DATE NOT NULL
);


--
-- Name: client_client_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.client_client_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: client_client_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.client_client_id_seq OWNED BY public.client.client_id;


--
-- Name: employee; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.employee (
    employee_id integer NOT NULL,
    person_id integer NOT NULL,
    hired_at date DEFAULT CURRENT_DATE NOT NULL,
    salary numeric(10,2) NOT NULL,
    fired_at date,
    CONSTRAINT employee_fired_check CHECK (((fired_at IS NULL) OR (fired_at >= hired_at))),
    CONSTRAINT employee_salary_check CHECK ((salary > (0)::numeric))
);


--
-- Name: employee_employee_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.employee_employee_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: employee_employee_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.employee_employee_id_seq OWNED BY public.employee.employee_id;


--
-- Name: ledger_entry; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ledger_entry (
    entry_id bigint NOT NULL,
    operation_id bigint NOT NULL,
    account_id integer NOT NULL,
    amount_delta numeric(14,2) NOT NULL,
    CONSTRAINT ledger_entry_amount_delta_check CHECK ((amount_delta <> (0)::numeric))
);


--
-- Name: ledger_entry_entry_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ledger_entry_entry_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ledger_entry_entry_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ledger_entry_entry_id_seq OWNED BY public.ledger_entry.entry_id;


--
-- Name: loan; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.loan (
    loan_id integer NOT NULL,
    client_id integer NOT NULL,
    employee_id integer NOT NULL,
    amount numeric(14,2) NOT NULL,
    rate numeric(5,2) NOT NULL,
    term_months integer NOT NULL,
    issue_date date DEFAULT CURRENT_DATE NOT NULL,
    status character varying(10) DEFAULT 'active'::character varying NOT NULL,
    product_id integer NOT NULL,
    account_id integer NOT NULL,
    application_id integer NOT NULL,
    CONSTRAINT loan_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT loan_rate_check CHECK (((rate >= (0)::numeric) AND (rate <= (40)::numeric))),
    CONSTRAINT loan_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'overdue'::character varying, 'closed'::character varying])::text[]))),
    CONSTRAINT loan_term_months_check CHECK ((term_months >= 6))
);


--
-- Name: loan_application; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.loan_application (
    application_id integer NOT NULL,
    client_id integer NOT NULL,
    product_id integer NOT NULL,
    account_id integer NOT NULL,
    amount numeric(14,2) NOT NULL,
    term_months integer NOT NULL,
    status character varying(10) DEFAULT 'new'::character varying NOT NULL,
    created_at date DEFAULT CURRENT_DATE NOT NULL,
    decided_at date,
    decided_by integer,
    rejection_reason text,
    CONSTRAINT loan_application_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT loan_application_check CHECK (((((status)::text = 'new'::text) AND (decided_at IS NULL) AND (decided_by IS NULL)) OR (((status)::text <> 'new'::text) AND (decided_at IS NOT NULL) AND (decided_by IS NOT NULL)))),
    CONSTRAINT loan_application_check1 CHECK (((decided_at IS NULL) OR (decided_at >= created_at))),
    CONSTRAINT loan_application_status_check CHECK (((status)::text = ANY ((ARRAY['new'::character varying, 'approved'::character varying, 'rejected'::character varying])::text[]))),
    CONSTRAINT loan_application_term_months_check CHECK (((term_months >= 6) AND (term_months <= 300)))
);


--
-- Name: loan_application_application_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.loan_application_application_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: loan_application_application_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.loan_application_application_id_seq OWNED BY public.loan_application.application_id;


--
-- Name: loan_balance; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.loan_balance (
    loan_id integer NOT NULL,
    total_due numeric(14,2) NOT NULL,
    paid numeric(14,2) DEFAULT 0 NOT NULL,
    CONSTRAINT loan_balance_check CHECK (((paid >= (0)::numeric) AND (paid <= total_due))),
    CONSTRAINT loan_balance_total_due_check CHECK ((total_due > (0)::numeric))
);


--
-- Name: loan_borrower; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.loan_borrower (
    loan_id integer NOT NULL,
    client_id integer NOT NULL,
    role character varying(20) NOT NULL,
    CONSTRAINT loan_borrower_role_check CHECK (((role)::text = ANY ((ARRAY['co_borrower'::character varying, 'guarantor'::character varying])::text[])))
);


--
-- Name: loan_loan_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.loan_loan_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: loan_loan_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.loan_loan_id_seq OWNED BY public.loan.loan_id;


--
-- Name: loan_product; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.loan_product (
    product_id integer NOT NULL,
    product_type character varying(20) NOT NULL,
    title character varying(100) NOT NULL,
    min_age integer NOT NULL,
    min_term_months integer NOT NULL,
    max_term_months integer NOT NULL,
    CONSTRAINT loan_product_check CHECK ((max_term_months >= min_term_months)),
    CONSTRAINT loan_product_max_term_months_check CHECK ((max_term_months <= 300)),
    CONSTRAINT loan_product_min_age_check CHECK ((min_age >= 18)),
    CONSTRAINT loan_product_min_term_months_check CHECK ((min_term_months >= 6)),
    CONSTRAINT loan_product_product_type_check CHECK (((product_type)::text = ANY ((ARRAY['consumer'::character varying, 'mortgage'::character varying, 'installment'::character varying])::text[])))
);


--
-- Name: loan_product_product_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.loan_product_product_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: loan_product_product_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.loan_product_product_id_seq OWNED BY public.loan_product.product_id;


--
-- Name: payment; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payment (
    payment_id integer NOT NULL,
    schedule_id integer NOT NULL,
    paid_at date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric(14,2) NOT NULL,
    operation_id bigint NOT NULL,
    CONSTRAINT payment_amount_check CHECK ((amount > (0)::numeric))
);


--
-- Name: payment_schedule; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payment_schedule (
    schedule_id integer NOT NULL,
    loan_id integer NOT NULL,
    payment_no integer NOT NULL,
    due_date date NOT NULL,
    amount_due numeric(14,2) NOT NULL,
    CONSTRAINT payment_schedule_amount_due_check CHECK ((amount_due > (0)::numeric)),
    CONSTRAINT payment_schedule_payment_no_check CHECK ((payment_no > 0))
);


--
-- Name: mv_monthly_cashflow; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.mv_monthly_cashflow AS
 SELECT (date_trunc('month'::text, (p.paid_at)::timestamp with time zone))::date AS month,
    l.product_id,
    count(*) AS payment_count,
    sum(p.amount) AS amount
   FROM ((public.payment p
     JOIN public.payment_schedule s USING (schedule_id))
     JOIN public.loan l USING (loan_id))
  GROUP BY ((date_trunc('month'::text, (p.paid_at)::timestamp with time zone))::date), l.product_id
  WITH NO DATA;


--
-- Name: payment_payment_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.payment_payment_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: payment_payment_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.payment_payment_id_seq OWNED BY public.payment.payment_id;


--
-- Name: payment_schedule_schedule_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.payment_schedule_schedule_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: payment_schedule_schedule_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.payment_schedule_schedule_id_seq OWNED BY public.payment_schedule.schedule_id;


--
-- Name: penalty; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.penalty (
    penalty_id bigint NOT NULL,
    schedule_id integer NOT NULL,
    accrued_on date NOT NULL,
    amount numeric(14,2) NOT NULL,
    status character varying(10) DEFAULT 'accrued'::character varying NOT NULL,
    CONSTRAINT penalty_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT penalty_status_check CHECK (((status)::text = ANY ((ARRAY['accrued'::character varying, 'waived'::character varying])::text[])))
);


--
-- Name: penalty_penalty_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.penalty_penalty_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: penalty_penalty_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.penalty_penalty_id_seq OWNED BY public.penalty.penalty_id;


--
-- Name: person; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.person (
    person_id integer NOT NULL,
    full_name character varying(150) NOT NULL,
    passport character varying(20) NOT NULL,
    phone character varying(20),
    birth_date date NOT NULL,
    CONSTRAINT person_birth_date_check CHECK ((birth_date > '1900-01-01'::date)),
    CONSTRAINT person_phone_11 CHECK (((phone)::text ~ '^(\+7|8)[0-9]{10}$'::text))
);


--
-- Name: person_person_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.person_person_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: person_person_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.person_person_id_seq OWNED BY public.person.person_id;


--
-- Name: product_rate; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product_rate (
    rate_id integer NOT NULL,
    product_id integer NOT NULL,
    max_rate numeric(5,2) NOT NULL,
    valid_from date NOT NULL,
    valid_to date,
    CONSTRAINT product_rate_check CHECK (((valid_to IS NULL) OR (valid_to > valid_from))),
    CONSTRAINT product_rate_max_rate_check CHECK (((max_rate >= (0)::numeric) AND (max_rate <= (40)::numeric)))
);


--
-- Name: product_rate_rate_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.product_rate_rate_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: product_rate_rate_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.product_rate_rate_id_seq OWNED BY public.product_rate.rate_id;


--
-- Name: report_clients_without_loans; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_clients_without_loans AS
 SELECT c.client_id,
    p.full_name,
    count(a.account_id) AS account_count
   FROM ((public.client c
     JOIN public.person p USING (person_id))
     LEFT JOIN public.account a USING (client_id))
  WHERE (NOT (EXISTS ( SELECT 1
           FROM public.loan l
          WHERE (l.client_id = c.client_id))))
  GROUP BY c.client_id, p.full_name;


--
-- Name: report_contracts; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_contracts AS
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
   FROM ((((((public.loan l
     JOIN public.client c USING (client_id))
     JOIN public.person p USING (person_id))
     JOIN public.employee e ON ((e.employee_id = l.employee_id)))
     JOIN public.person ep ON ((ep.person_id = e.person_id)))
     JOIN public.loan_product pr ON ((pr.product_id = l.product_id)))
     JOIN public.loan_balance b ON ((b.loan_id = l.loan_id)));


--
-- Name: report_employee_rank; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_employee_rank AS
 SELECT employee_id,
    count(*) AS contracts,
    sum(amount) AS principal,
    rank() OVER (ORDER BY (sum(amount)) DESC) AS "position"
   FROM public.loan
  GROUP BY employee_id;


--
-- Name: report_payment_running; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_payment_running AS
 SELECT l.client_id,
    p.payment_id,
    p.paid_at,
    p.amount,
    sum(p.amount) OVER (PARTITION BY l.client_id ORDER BY p.paid_at, p.payment_id ROWS UNBOUNDED PRECEDING) AS running_total
   FROM ((public.payment p
     JOIN public.payment_schedule s USING (schedule_id))
     JOIN public.loan l USING (loan_id));


--
-- Name: report_repeat_borrowers; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_repeat_borrowers AS
 SELECT client_id,
    count(*) AS contracts,
    sum(amount) AS principal
   FROM public.loan
  GROUP BY client_id
 HAVING (count(*) >= 2);


--
-- Name: report_unpaid_contracts; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_unpaid_contracts AS
 SELECT loan_id,
    amount,
    client_id
   FROM public.loan l
  WHERE (NOT (EXISTS ( SELECT 1
           FROM (public.payment p
             JOIN public.payment_schedule s USING (schedule_id))
          WHERE (s.loan_id = l.loan_id))));


--
-- Name: v_loan_summary; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_loan_summary AS
SELECT
    NULL::integer AS loan_id,
    NULL::integer AS client_id,
    NULL::integer AS employee_id,
    NULL::integer AS product_id,
    NULL::integer AS account_id,
    NULL::date AS issue_date,
    NULL::character varying(10) AS status,
    NULL::numeric(14,2) AS amount,
    NULL::numeric(14,2) AS total_due,
    NULL::numeric(14,2) AS paid,
    NULL::numeric AS remaining,
    NULL::bigint AS unpaid_items;


--
-- Name: v_schedule_status; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_schedule_status AS
SELECT
    NULL::integer AS schedule_id,
    NULL::integer AS loan_id,
    NULL::integer AS payment_no,
    NULL::date AS due_date,
    NULL::numeric(14,2) AS amount_due,
    NULL::numeric AS paid,
    NULL::numeric AS remaining;


--
-- Name: account account_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account ALTER COLUMN account_id SET DEFAULT nextval('public.account_account_id_seq'::regclass);


--
-- Name: audit_log audit_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log ALTER COLUMN audit_id SET DEFAULT nextval('public.audit_log_audit_id_seq'::regclass);


--
-- Name: bank_operation operation_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bank_operation ALTER COLUMN operation_id SET DEFAULT nextval('public.bank_operation_operation_id_seq'::regclass);


--
-- Name: client client_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client ALTER COLUMN client_id SET DEFAULT nextval('public.client_client_id_seq'::regclass);


--
-- Name: employee employee_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.employee ALTER COLUMN employee_id SET DEFAULT nextval('public.employee_employee_id_seq'::regclass);


--
-- Name: ledger_entry entry_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ledger_entry ALTER COLUMN entry_id SET DEFAULT nextval('public.ledger_entry_entry_id_seq'::regclass);


--
-- Name: loan loan_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan ALTER COLUMN loan_id SET DEFAULT nextval('public.loan_loan_id_seq'::regclass);


--
-- Name: loan_application application_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_application ALTER COLUMN application_id SET DEFAULT nextval('public.loan_application_application_id_seq'::regclass);


--
-- Name: loan_product product_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_product ALTER COLUMN product_id SET DEFAULT nextval('public.loan_product_product_id_seq'::regclass);


--
-- Name: payment payment_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment ALTER COLUMN payment_id SET DEFAULT nextval('public.payment_payment_id_seq'::regclass);


--
-- Name: payment_schedule schedule_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_schedule ALTER COLUMN schedule_id SET DEFAULT nextval('public.payment_schedule_schedule_id_seq'::regclass);


--
-- Name: penalty penalty_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.penalty ALTER COLUMN penalty_id SET DEFAULT nextval('public.penalty_penalty_id_seq'::regclass);


--
-- Name: person person_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person ALTER COLUMN person_id SET DEFAULT nextval('public.person_person_id_seq'::regclass);


--
-- Name: product_rate rate_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_rate ALTER COLUMN rate_id SET DEFAULT nextval('public.product_rate_rate_id_seq'::regclass);


--
-- Name: account account_account_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account
    ADD CONSTRAINT account_account_number_key UNIQUE (account_number);


--
-- Name: account account_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account
    ADD CONSTRAINT account_pkey PRIMARY KEY (account_id);


--
-- Name: app_session app_session_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_session
    ADD CONSTRAINT app_session_pkey PRIMARY KEY (token_hash);


--
-- Name: app_user app_user_client_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_user
    ADD CONSTRAINT app_user_client_id_key UNIQUE (client_id);


--
-- Name: app_user app_user_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_user
    ADD CONSTRAINT app_user_email_key UNIQUE (email);


--
-- Name: app_user app_user_employee_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_user
    ADD CONSTRAINT app_user_employee_id_key UNIQUE (employee_id);


--
-- Name: app_user app_user_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_user
    ADD CONSTRAINT app_user_pkey PRIMARY KEY (user_id);


--
-- Name: audit_log audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (audit_id);


--
-- Name: bank_operation bank_operation_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bank_operation
    ADD CONSTRAINT bank_operation_pkey PRIMARY KEY (operation_id);


--
-- Name: client client_person_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client
    ADD CONSTRAINT client_person_id_key UNIQUE (person_id);


--
-- Name: client client_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client
    ADD CONSTRAINT client_pkey PRIMARY KEY (client_id);


--
-- Name: employee employee_person_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.employee
    ADD CONSTRAINT employee_person_id_key UNIQUE (person_id);


--
-- Name: employee employee_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.employee
    ADD CONSTRAINT employee_pkey PRIMARY KEY (employee_id);


--
-- Name: ledger_entry ledger_entry_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ledger_entry
    ADD CONSTRAINT ledger_entry_pkey PRIMARY KEY (entry_id);


--
-- Name: loan loan_application_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan
    ADD CONSTRAINT loan_application_id_key UNIQUE (application_id);


--
-- Name: loan_application loan_application_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_application
    ADD CONSTRAINT loan_application_pkey PRIMARY KEY (application_id);


--
-- Name: loan_balance loan_balance_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_balance
    ADD CONSTRAINT loan_balance_pkey PRIMARY KEY (loan_id);


--
-- Name: loan_borrower loan_borrower_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_borrower
    ADD CONSTRAINT loan_borrower_pkey PRIMARY KEY (loan_id, client_id);


--
-- Name: loan loan_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan
    ADD CONSTRAINT loan_pkey PRIMARY KEY (loan_id);


--
-- Name: loan_product loan_product_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_product
    ADD CONSTRAINT loan_product_pkey PRIMARY KEY (product_id);


--
-- Name: loan_product loan_product_product_type_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_product
    ADD CONSTRAINT loan_product_product_type_key UNIQUE (product_type);


--
-- Name: payment payment_operation_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment
    ADD CONSTRAINT payment_operation_id_key UNIQUE (operation_id);


--
-- Name: payment payment_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment
    ADD CONSTRAINT payment_pkey PRIMARY KEY (payment_id);


--
-- Name: payment_schedule payment_schedule_loan_id_payment_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_schedule
    ADD CONSTRAINT payment_schedule_loan_id_payment_no_key UNIQUE (loan_id, payment_no);


--
-- Name: payment_schedule payment_schedule_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_schedule
    ADD CONSTRAINT payment_schedule_pkey PRIMARY KEY (schedule_id);


--
-- Name: penalty penalty_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.penalty
    ADD CONSTRAINT penalty_pkey PRIMARY KEY (penalty_id);


--
-- Name: penalty penalty_schedule_id_accrued_on_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.penalty
    ADD CONSTRAINT penalty_schedule_id_accrued_on_key UNIQUE (schedule_id, accrued_on);


--
-- Name: person person_passport_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person
    ADD CONSTRAINT person_passport_key UNIQUE (passport);


--
-- Name: person person_phone_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person
    ADD CONSTRAINT person_phone_key UNIQUE (phone);


--
-- Name: person person_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person
    ADD CONSTRAINT person_pkey PRIMARY KEY (person_id);


--
-- Name: product_rate product_rate_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_rate
    ADD CONSTRAINT product_rate_pkey PRIMARY KEY (rate_id);


--
-- Name: product_rate product_rate_product_id_daterange_excl; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_rate
    ADD CONSTRAINT product_rate_product_id_daterange_excl EXCLUDE USING gist (product_id WITH =, daterange(valid_from, valid_to, '[)'::text) WITH &&);


--
-- Name: idx_ledger_account_recent; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ledger_account_recent ON public.ledger_entry USING btree (account_id, entry_id DESC);


--
-- Name: idx_ledger_operation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ledger_operation ON public.ledger_entry USING btree (operation_id);


--
-- Name: idx_loan_client_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_loan_client_date ON public.loan USING btree (client_id, issue_date DESC, loan_id DESC);


--
-- Name: idx_payment_schedule; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_payment_schedule ON public.payment USING btree (schedule_id);


--
-- Name: idx_schedule_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_schedule_due ON public.payment_schedule USING btree (due_date);


--
-- Name: idx_schedule_loan; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_schedule_loan ON public.payment_schedule USING btree (loan_id);


--
-- Name: idx_session_expiry; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_session_expiry ON public.app_session USING btree (expires_at);


--
-- Name: idx_session_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_session_user ON public.app_session USING btree (user_id);


--
-- Name: mv_monthly_cashflow_pk; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX mv_monthly_cashflow_pk ON public.mv_monthly_cashflow USING btree (month, product_id);


--
-- Name: v_loan_summary _RETURN; Type: RULE; Schema: public; Owner: -
--

CREATE OR REPLACE VIEW public.v_loan_summary AS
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
   FROM ((public.loan l
     JOIN public.loan_balance b USING (loan_id))
     LEFT JOIN public.v_schedule_status s USING (loan_id))
  GROUP BY l.loan_id, b.loan_id;


--
-- Name: v_schedule_status _RETURN; Type: RULE; Schema: public; Owner: -
--

CREATE OR REPLACE VIEW public.v_schedule_status AS
 SELECT s.schedule_id,
    s.loan_id,
    s.payment_no,
    s.due_date,
    s.amount_due,
    COALESCE(sum(p.amount), (0)::numeric) AS paid,
    (s.amount_due - COALESCE(sum(p.amount), (0)::numeric)) AS remaining
   FROM (public.payment_schedule s
     LEFT JOIN public.payment p ON ((p.schedule_id = s.schedule_id)))
  GROUP BY s.schedule_id;


--
-- Name: loan_application trg_application; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_application BEFORE INSERT OR UPDATE ON public.loan_application FOR EACH ROW EXECUTE FUNCTION public.check_application();


--
-- Name: loan trg_approved_application; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_approved_application BEFORE INSERT OR UPDATE ON public.loan FOR EACH ROW EXECUTE FUNCTION public.check_approved_application();


--
-- Name: account trg_audit_account; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_audit_account AFTER INSERT OR DELETE OR UPDATE ON public.account FOR EACH ROW EXECUTE FUNCTION public.audit_row('account_id');


--
-- Name: loan trg_audit_loan; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_audit_loan AFTER INSERT OR DELETE OR UPDATE ON public.loan FOR EACH ROW EXECUTE FUNCTION public.audit_row('loan_id');


--
-- Name: client trg_client_adult; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_client_adult BEFORE INSERT OR UPDATE ON public.client FOR EACH ROW EXECUTE FUNCTION public.check_client_adult();


--
-- Name: ledger_entry trg_ledger_apply; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_ledger_apply AFTER INSERT ON public.ledger_entry FOR EACH ROW EXECUTE FUNCTION public.apply_ledger_entry();


--
-- Name: ledger_entry trg_ledger_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_ledger_immutable BEFORE DELETE OR UPDATE ON public.ledger_entry FOR EACH ROW EXECUTE FUNCTION public.prevent_ledger_change();


--
-- Name: loan trg_loan_rules; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_loan_rules BEFORE INSERT OR UPDATE ON public.loan FOR EACH ROW EXECUTE FUNCTION public.check_loan_rules();


--
-- Name: ledger_entry trg_operation_balanced; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_operation_balanced AFTER INSERT ON public.ledger_entry DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_operation_balanced();


--
-- Name: bank_operation trg_operation_complete; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_operation_complete AFTER INSERT ON public.bank_operation DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_operation_complete();


--
-- Name: loan_application trg_product_limits; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_product_limits BEFORE INSERT OR UPDATE ON public.loan_application FOR EACH ROW EXECUTE FUNCTION public.check_product_limits();


--
-- Name: account account_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account
    ADD CONSTRAINT account_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.client(client_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: app_session app_session_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_session
    ADD CONSTRAINT app_session_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.app_user(user_id) ON DELETE CASCADE;


--
-- Name: app_user app_user_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_user
    ADD CONSTRAINT app_user_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.client(client_id) ON DELETE RESTRICT;


--
-- Name: app_user app_user_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_user
    ADD CONSTRAINT app_user_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.employee(employee_id) ON DELETE RESTRICT;


--
-- Name: bank_operation bank_operation_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bank_operation
    ADD CONSTRAINT bank_operation_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.employee(employee_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: client client_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client
    ADD CONSTRAINT client_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.person(person_id) ON DELETE RESTRICT;


--
-- Name: employee employee_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.employee
    ADD CONSTRAINT employee_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.person(person_id) ON DELETE RESTRICT;


--
-- Name: ledger_entry ledger_entry_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ledger_entry
    ADD CONSTRAINT ledger_entry_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.account(account_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: ledger_entry ledger_entry_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ledger_entry
    ADD CONSTRAINT ledger_entry_operation_id_fkey FOREIGN KEY (operation_id) REFERENCES public.bank_operation(operation_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan loan_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan
    ADD CONSTRAINT loan_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.account(account_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan_application loan_application_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_application
    ADD CONSTRAINT loan_application_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.account(account_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan_application loan_application_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_application
    ADD CONSTRAINT loan_application_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.client(client_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan_application loan_application_decided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_application
    ADD CONSTRAINT loan_application_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES public.employee(employee_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan loan_application_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan
    ADD CONSTRAINT loan_application_id_fkey FOREIGN KEY (application_id) REFERENCES public.loan_application(application_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan_application loan_application_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_application
    ADD CONSTRAINT loan_application_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.loan_product(product_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan_balance loan_balance_loan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_balance
    ADD CONSTRAINT loan_balance_loan_id_fkey FOREIGN KEY (loan_id) REFERENCES public.loan(loan_id) ON UPDATE RESTRICT ON DELETE CASCADE;


--
-- Name: loan_borrower loan_borrower_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_borrower
    ADD CONSTRAINT loan_borrower_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.client(client_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: loan_borrower loan_borrower_loan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan_borrower
    ADD CONSTRAINT loan_borrower_loan_id_fkey FOREIGN KEY (loan_id) REFERENCES public.loan(loan_id) ON UPDATE RESTRICT ON DELETE CASCADE;


--
-- Name: loan loan_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan
    ADD CONSTRAINT loan_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.client(client_id) ON DELETE RESTRICT;


--
-- Name: loan loan_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan
    ADD CONSTRAINT loan_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.employee(employee_id) ON DELETE RESTRICT;


--
-- Name: loan loan_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loan
    ADD CONSTRAINT loan_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.loan_product(product_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: payment payment_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment
    ADD CONSTRAINT payment_operation_id_fkey FOREIGN KEY (operation_id) REFERENCES public.bank_operation(operation_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: payment payment_schedule_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment
    ADD CONSTRAINT payment_schedule_id_fkey FOREIGN KEY (schedule_id) REFERENCES public.payment_schedule(schedule_id) ON DELETE RESTRICT;


--
-- Name: payment_schedule payment_schedule_loan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_schedule
    ADD CONSTRAINT payment_schedule_loan_id_fkey FOREIGN KEY (loan_id) REFERENCES public.loan(loan_id) ON DELETE CASCADE;


--
-- Name: penalty penalty_schedule_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.penalty
    ADD CONSTRAINT penalty_schedule_id_fkey FOREIGN KEY (schedule_id) REFERENCES public.payment_schedule(schedule_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- Name: product_rate product_rate_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_rate
    ADD CONSTRAINT product_rate_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.loan_product(product_id) ON UPDATE RESTRICT ON DELETE RESTRICT;


--
-- PostgreSQL database dump complete
--

\unrestrict yZxdmLIOJjYHcHeKgYQecFnLqspEntwmkkagbWw7Xk8HyfFHFwZqlQvuGvRveyt

