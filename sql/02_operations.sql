CREATE OR REPLACE FUNCTION submit_application(p_client integer, p_product integer, p_account integer, p_amount numeric, p_term integer, p_on date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE id INT;
BEGIN
 IF NOT EXISTS(SELECT FROM account WHERE account_id=p_account AND client_id=p_client
      AND account_type='client' FOR KEY SHARE) THEN
    RAISE EXCEPTION 'Счёт не принадлежит клиенту';
 END IF;
 INSERT INTO loan_application(product_id,account_id,amount,term_months,created_at)
 VALUES(p_product,p_account,p_amount,p_term,p_on) RETURNING application_id INTO id;
 RETURN id;
END $$;

CREATE OR REPLACE FUNCTION decide_application(p_id integer, p_employee integer, p_approve boolean, p_rate numeric, p_on date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE a v_application%ROWTYPE;
BEGIN
 SELECT * INTO a FROM v_application WHERE application_id=p_id FOR UPDATE;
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

CREATE OR REPLACE FUNCTION reject_application(p_id integer, p_employee integer, p_reason text) RETURNS void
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

CREATE OR REPLACE FUNCTION issue_loan(p_client_id integer, p_employee_id integer, p_product_id integer, p_account_id integer, p_amount numeric, p_rate numeric, p_term_months integer, p_issue_date date DEFAULT CURRENT_DATE) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE id INT; app INT; bank_id INT;
BEGIN
 SELECT application_id INTO app FROM v_application a WHERE a.status='approved'
 AND (a.client_id,a.decided_by,a.product_id,a.account_id,a.amount,a.term_months)
   =(p_client_id,p_employee_id,p_product_id,p_account_id,p_amount,p_term_months)
 AND a.decided_at<=p_issue_date AND NOT EXISTS(SELECT 1 FROM loan l WHERE l.application_id=a.application_id)
 ORDER BY application_id LIMIT 1 FOR UPDATE OF a;
 IF app IS NULL THEN RAISE EXCEPTION 'Нет подходящей одобренной заявки'; END IF;
 INSERT INTO loan(application_id,rate,issue_date) VALUES(app,p_rate,p_issue_date)
 RETURNING loan_id INTO id;
 PERFORM generate_schedule(id);
 INSERT INTO loan_balance SELECT id,SUM(amount_due),0 FROM payment_schedule WHERE loan_id=id;
 SELECT account_id INTO bank_id FROM account WHERE account_type='bank' ORDER BY account_id LIMIT 1;
 PERFORM post_transfer(bank_id,p_account_id,p_amount,'loan_disbursement',p_issue_date,'Выдача по договору '||id,p_employee_id);
 RETURN id;
END $$;

CREATE OR REPLACE FUNCTION generate_schedule(p_loan_id integer) RETURNS void
    LANGUAGE sql
    AS $$
 INSERT INTO payment_schedule(loan_id,payment_no,due_date,amount_due)
 SELECT l.loan_id,n,(l.issue_date+make_interval(months=>n))::date,
 CASE WHEN n=l.term_months
 THEN ROUND(l.amount*(1+l.rate/100*l.term_months/12.0),2)
      -ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2)*(l.term_months-1)
 ELSE ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2) END
 FROM v_contract l CROSS JOIN LATERAL generate_series(1,l.term_months) n
 WHERE l.loan_id=p_loan_id;
$$;

CREATE OR REPLACE PROCEDURE make_payment(IN p_loan_id integer, IN p_amount numeric, IN p_paid_at date DEFAULT CURRENT_DATE)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE b loan_balance%ROWTYPE; l v_contract%ROWTYPE; s RECORD; op BIGINT; bank_id INT;
BEGIN
 SELECT * INTO b FROM loan_balance WHERE loan_id=p_loan_id FOR UPDATE;
 IF NOT FOUND OR b.paid>=b.total_due THEN RAISE EXCEPTION 'Договор отсутствует или уже погашен'; END IF;
 SELECT * INTO l FROM v_contract WHERE loan_id=p_loan_id;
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

CREATE OR REPLACE PROCEDURE repay_early(IN p_id integer, IN p_amount numeric, IN p_on date DEFAULT CURRENT_DATE)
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

CREATE OR REPLACE FUNCTION post_transfer(p_from integer, p_to integer, p_amount numeric, p_type text, p_on date, p_note text DEFAULT ''::text, p_employee integer DEFAULT NULL::integer) RETURNS bigint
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

CREATE OR REPLACE FUNCTION deposit(p_account integer, p_amount numeric, p_on date DEFAULT CURRENT_DATE) RETURNS bigint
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

CREATE OR REPLACE FUNCTION transfer(p_from integer, p_to integer, p_amount numeric, p_on date DEFAULT CURRENT_DATE) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 IF (SELECT COUNT(*) FROM account WHERE account_id IN(p_from,p_to) AND account_type='client')<>2 THEN
    RAISE EXCEPTION 'Перевод допускается между разными клиентскими счетами'; END IF;
 RETURN post_transfer(p_from,p_to,p_amount,'transfer',p_on,'Перевод между клиентскими счетами');
END $$;

CREATE OR REPLACE FUNCTION accrue_penalties(p_on date DEFAULT CURRENT_DATE) RETURNS integer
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

CREATE OR REPLACE FUNCTION mark_overdue_loans(p_today date DEFAULT CURRENT_DATE) RETURNS integer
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

CREATE OR REPLACE FUNCTION run_daily(p_on date DEFAULT CURRENT_DATE) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE lrec RECORD; srec RECORD; remaining_cash NUMERIC; failures INT:=0; payments INT:=0; pen INT; overdue INT;
BEGIN
 FOR lrec IN SELECT DISTINCT l.loan_id,l.account_id FROM v_contract l JOIN v_schedule_status v USING(loan_id)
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

CREATE OR REPLACE FUNCTION auth_credentials(p_email text) RETURNS TABLE(user_id bigint, password_hash text, role character varying, client_id integer, employee_id integer, email character varying)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT u.user_id,u.password_hash,u.role,u.client_id,u.employee_id,u.email
    FROM app_user u LEFT JOIN employee e USING(employee_id)
    WHERE u.email=lower(p_email) AND (u.role<>'manager' OR
      (e.hired_at<=current_date AND (e.fired_at IS NULL OR e.fired_at>current_date)));
$$;

CREATE OR REPLACE FUNCTION auth_register(p_email text, p_hash text, p_last text, p_first text, p_middle text, p_passport text, p_phone text, p_birth date) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE new_client integer; new_user bigint;
BEGIN
    new_client := create_client(p_last,p_first,p_middle,p_passport,p_phone,p_birth,current_date);
    INSERT INTO app_user(email,password_hash,role,client_id)
    VALUES(lower(p_email),p_hash,'client',new_client) RETURNING user_id INTO new_user;
    RETURN new_user;
END $$;

CREATE OR REPLACE FUNCTION auth_session_create(p_user bigint, p_hash text, p_expiry timestamp with time zone) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    DELETE FROM app_session WHERE expires_at<=current_timestamp;
    INSERT INTO app_session(token_hash,user_id,expires_at) VALUES(p_hash,p_user,p_expiry);
END $$;

CREATE OR REPLACE FUNCTION auth_session_revoke(p_hash text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    DELETE FROM app_session WHERE token_hash=p_hash;
$$;

CREATE OR REPLACE FUNCTION auth_session_user(p_hash text) RETURNS TABLE(user_id bigint, role character varying, client_id integer, employee_id integer, email character varying)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT u.user_id,u.role,u.client_id,u.employee_id,u.email FROM app_session s
    JOIN app_user u USING(user_id) LEFT JOIN employee e USING(employee_id)
    WHERE s.token_hash=p_hash AND s.expires_at>current_timestamp AND (u.role<>'manager' OR
      (e.hired_at<=current_date AND (e.fired_at IS NULL OR e.fired_at>current_date)));
$$;

CREATE OR REPLACE FUNCTION create_client(p_last text, p_first text, p_middle text, p_passport text, p_phone text, p_birth date, p_registered date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE person INT; id INT;
BEGIN
 IF length(trim(p_last))=0 OR length(trim(p_first))=0 OR length(trim(p_passport))=0 THEN RAISE EXCEPTION 'Пустые данные'; END IF;
 INSERT INTO person(last_name,first_name,middle_name,passport,phone,birth_date) VALUES(trim(p_last),trim(p_first),nullif(trim(p_middle),''),p_passport,p_phone,p_birth) RETURNING person_id INTO person;
 INSERT INTO client(person_id,registered_at) VALUES(person,p_registered) RETURNING client_id INTO id;
 RETURN id;
END $$;

CREATE OR REPLACE FUNCTION delete_account(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 DELETE FROM account WHERE account_id=p_id AND account_type='client' AND balance=0;
 IF NOT FOUND THEN RAISE EXCEPTION 'Удаляется только пустой клиентский счёт'; END IF;
END $$;

CREATE OR REPLACE FUNCTION delete_application(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 DELETE FROM loan_application WHERE application_id=p_id AND status='new';
 IF NOT FOUND THEN RAISE EXCEPTION 'Удаляется только новая заявка'; END IF;
END $$;

CREATE OR REPLACE FUNCTION delete_client(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE id INT;
BEGIN
 DELETE FROM client WHERE client_id=p_id RETURNING person_id INTO id;
 IF id IS NULL THEN RAISE EXCEPTION 'Клиент не найден'; END IF;
 DELETE FROM person WHERE person_id=id AND NOT EXISTS(SELECT 1 FROM employee WHERE person_id=id);
END $$;

CREATE OR REPLACE FUNCTION open_account(p_client integer, p_number text, p_on date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE id INT;
BEGIN
 IF p_on<(SELECT registered_at FROM client WHERE client_id=p_client) THEN RAISE EXCEPTION 'Счёт раньше регистрации'; END IF;
 INSERT INTO account(account_number,account_type,client_id,opened_at)
 VALUES(p_number,'client',p_client,p_on) RETURNING account_id INTO id;RETURN id;
END $$;

CREATE OR REPLACE FUNCTION update_account(p_id integer, p_number text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 UPDATE account SET account_number=p_number WHERE account_id=p_id AND account_type='client';
 IF NOT FOUND THEN RAISE EXCEPTION 'Клиентский счёт не найден'; END IF;
END $$;

CREATE OR REPLACE FUNCTION update_application(p_id integer, p_amount numeric, p_term integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 UPDATE loan_application SET amount=p_amount,term_months=p_term WHERE application_id=p_id AND status='new';
 IF NOT FOUND THEN RAISE EXCEPTION 'Новая заявка не найдена'; END IF;
END $$;

CREATE OR REPLACE FUNCTION update_client(p_id integer, p_last text, p_first text, p_middle text, p_phone text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
 UPDATE person SET last_name=trim(p_last),first_name=trim(p_first),middle_name=nullif(trim(p_middle),''),phone=p_phone WHERE person_id=(SELECT person_id FROM client WHERE client_id=p_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'Клиент не найден'; END IF;
END $$;

SET default_tablespace = '';

SET default_table_access_method = heap;
