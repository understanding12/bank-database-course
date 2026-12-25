-- Версия 5. Применяется к v4 одной транзакцией. Старые версии последовательно
-- обновляются через bootstrap.py. Внешние номера договоров и счетов сохраняются.
BEGIN;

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

-- Прежние записи введены в порядке Фамилия Имя [Отчество].
-- Все слова после имени сохраняются. Незаполненное отчество представлено NULL.
ALTER TABLE person ADD COLUMN last_name text, ADD COLUMN first_name text, ADD COLUMN middle_name text;
-- При разделении имени не переоцениваем формат ранее сохранённых телефонов.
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


-- В отчётах и при поиске ФИО собирается из трёх частей.
CREATE VIEW v_person AS
SELECT p.person_id,p.last_name,p.first_name,p.middle_name,p.phone,p.birth_date,
       concat_ws(' ',last_name,first_name,middle_name) AS full_name FROM person p;

-- У платежа уже есть уникальная денежная операция. Одно начисление в сутки на пункт графика.
ALTER TABLE payment DROP CONSTRAINT payment_pkey, DROP CONSTRAINT payment_operation_id_key,
    DROP COLUMN payment_id, ADD PRIMARY KEY(operation_id);
ALTER TABLE penalty DROP CONSTRAINT penalty_pkey, DROP CONSTRAINT penalty_schedule_id_accrued_on_key,
    DROP COLUMN penalty_id, ADD PRIMARY KEY(schedule_id,accrued_on);

-- Владелец счёта определяет заявителя на всём сроке жизни заявки и договора.
CREATE FUNCTION protect_account_owner() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.client_id IS DISTINCT FROM OLD.client_id OR NEW.account_type <> OLD.account_type THEN
        RAISE EXCEPTION 'Владелец и тип счёта неизменяемы';
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER trg_account_owner BEFORE UPDATE OF client_id,account_type ON account
FOR EACH ROW EXECUTE FUNCTION protect_account_owner();

ALTER TABLE loan_application DROP COLUMN client_id;
ALTER TABLE loan DROP COLUMN client_id, DROP COLUMN employee_id, DROP COLUMN product_id,
    DROP COLUMN account_id, DROP COLUMN amount, DROP COLUMN term_months;

CREATE INDEX IF NOT EXISTS idx_application_account_recent ON loan_application(account_id,created_at DESC,application_id DESC);

CREATE VIEW v_application AS
SELECT a.application_id,a.product_id,a.account_id,a.amount,a.term_months,
       a.status,a.created_at,a.decided_at,a.decided_by,a.rejection_reason,c.client_id
FROM loan_application a JOIN account c USING(account_id);

CREATE VIEW v_contract AS
SELECT l.loan_id,l.application_id,l.issue_date,l.rate,l.status,
       a.client_id,a.decided_by AS employee_id,a.product_id,a.account_id,a.amount,a.term_months
FROM loan l JOIN v_application a USING(application_id);

-- Модель договора хранит ссылку только на окончательное решение.
CREATE OR REPLACE FUNCTION check_approved_application() RETURNS trigger LANGUAGE plpgsql AS $$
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

CREATE OR REPLACE FUNCTION check_loan_rules() RETURNS trigger AS $$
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

    -- возраст на дату выдачи
    IF EXTRACT(YEAR FROM age(NEW.issue_date, v_birth)) < p.min_age THEN
        RAISE EXCEPTION 'Возраст клиента меньше % лет, выдача невозможна', p.min_age;
    END IF;

    -- срок по справочнику
    IF req.term_months < p.min_term_months OR req.term_months > p.max_term_months THEN
        RAISE EXCEPTION 'Срок % мес. вне допустимого диапазона % - % мес.',
            req.term_months, p.min_term_months, p.max_term_months;
    END IF;

    -- ставка не выше предельной, действовавшей на дату договора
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

    -- сотрудник не оформляет кредит самому себе
    IF v_emp_person = v_client_person THEN
        RAISE EXCEPTION 'Сотрудник не может оформить кредит самому себе';
    END IF;

    -- сотрудник работает в банке на дату договора
    IF v_hired > NEW.issue_date OR (v_fired IS NOT NULL AND v_fired <= NEW.issue_date) THEN
        RAISE EXCEPTION 'Сотрудник % не работал в банке на дату %', req.decided_by, NEW.issue_date;
    END IF;

    -- нельзя взять кредит до регистрации в банке
    IF NEW.issue_date < v_registered THEN
        RAISE EXCEPTION 'Дата договора % раньше даты регистрации клиента %', NEW.issue_date, v_registered;
    END IF;

    -- счёт зачисления принадлежит этому клиенту
    SELECT a.client_id, a.account_type INTO v_acc_client, v_acc_type
      FROM account a WHERE a.account_id = req.account_id;
    IF v_acc_type IS DISTINCT FROM 'client' OR v_acc_client IS DISTINCT FROM req.client_id THEN
        RAISE EXCEPTION 'Счёт % не принадлежит клиенту %', req.account_id, req.client_id;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION check_application() RETURNS trigger LANGUAGE plpgsql AS $$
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
 IF TG_OP='UPDATE' AND (NEW.application_id,NEW.account_id,NEW.created_at)
    IS DISTINCT FROM (OLD.application_id,OLD.account_id,OLD.created_at) THEN
    RAISE EXCEPTION 'Нельзя менять номер, счёт или дату заявки';
 END IF;
 IF TG_OP='UPDATE' AND OLD.status<>'new' AND NEW IS DISTINCT FROM OLD THEN
    RAISE EXCEPTION 'Решение по заявке уже принято'; END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION check_product_limits() RETURNS trigger LANGUAGE plpgsql AS $$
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

CREATE OR REPLACE FUNCTION submit_application(p_client INT,p_product INT,p_account INT,p_amount NUMERIC,
 p_term INT,p_on DATE DEFAULT CURRENT_DATE) RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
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

CREATE OR REPLACE FUNCTION decide_application(p_id INT,p_employee INT,p_approve BOOLEAN,p_rate NUMERIC,
 p_on DATE DEFAULT CURRENT_DATE) RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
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

CREATE OR REPLACE FUNCTION issue_loan(p_client_id INT,p_employee_id INT,p_product_id INT,
 p_account_id INT,p_amount NUMERIC,p_rate NUMERIC,p_term_months INT,p_issue_date DATE DEFAULT CURRENT_DATE)
RETURNS INT LANGUAGE plpgsql AS $$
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

CREATE OR REPLACE FUNCTION generate_schedule(p_loan_id INT) RETURNS VOID AS $$
 INSERT INTO payment_schedule(loan_id,payment_no,due_date,amount_due)
 SELECT l.loan_id,n,(l.issue_date+make_interval(months=>n))::date,
 CASE WHEN n=l.term_months
 THEN ROUND(l.amount*(1+l.rate/100*l.term_months/12.0),2)
      -ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2)*(l.term_months-1)
 ELSE ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2) END
 FROM v_contract l CROSS JOIN LATERAL generate_series(1,l.term_months) n
 WHERE l.loan_id=p_loan_id;
$$ LANGUAGE sql;

CREATE OR REPLACE PROCEDURE make_payment(p_loan_id INT,p_amount NUMERIC,p_paid_at DATE DEFAULT CURRENT_DATE)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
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

CREATE OR REPLACE FUNCTION run_daily(p_on DATE DEFAULT CURRENT_DATE) RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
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

CREATE VIEW v_loan_summary AS
SELECT l.loan_id,l.client_id,l.employee_id,l.product_id,l.account_id,l.issue_date,l.status,
       l.amount,b.total_due,b.paid,b.total_due-b.paid AS remaining,
       COUNT(s.schedule_id) FILTER(WHERE s.remaining>0) AS unpaid_items
FROM v_contract l JOIN loan_balance b USING(loan_id)
LEFT JOIN v_schedule_status s USING(loan_id) GROUP BY l.loan_id,l.client_id,l.employee_id,l.product_id,l.account_id,l.issue_date,l.status,l.amount,b.loan_id;

CREATE MATERIALIZED VIEW mv_monthly_cashflow AS
SELECT date_trunc('month',p.paid_at)::date AS month,l.product_id,
       COUNT(*) AS payment_count,SUM(p.amount) AS amount
FROM payment p JOIN payment_schedule s USING(schedule_id) JOIN v_contract l USING(loan_id)
GROUP BY 1,2;
CREATE UNIQUE INDEX mv_monthly_cashflow_pk ON mv_monthly_cashflow(month,product_id);

CREATE VIEW report_contracts AS
SELECT l.loan_id,l.client_id,l.employee_id,l.product_id,p.full_name AS client_name,
       ep.full_name AS employee_name,pr.title,l.amount,l.status,l.issue_date,b.total_due-b.paid AS remaining
FROM v_contract l JOIN client c USING(client_id) JOIN v_person p USING(person_id)
JOIN employee e ON e.employee_id=l.employee_id JOIN v_person ep ON ep.person_id=e.person_id
JOIN loan_product pr ON pr.product_id=l.product_id JOIN loan_balance b ON b.loan_id=l.loan_id;

CREATE VIEW report_clients_without_loans AS
SELECT c.client_id,p.full_name,COUNT(a.account_id) AS account_count
FROM client c JOIN v_person p USING(person_id) LEFT JOIN account a USING(client_id)
WHERE NOT EXISTS(SELECT 1 FROM v_contract l WHERE l.client_id=c.client_id)
GROUP BY c.client_id,p.full_name;

CREATE VIEW report_repeat_borrowers AS
SELECT client_id,COUNT(*) AS contracts,SUM(amount) AS principal
FROM v_contract GROUP BY client_id HAVING COUNT(*)>=2;

CREATE VIEW report_unpaid_contracts AS
SELECT l.loan_id,l.amount,l.client_id FROM v_contract l
WHERE NOT EXISTS(SELECT 1 FROM payment p JOIN payment_schedule s USING(schedule_id) WHERE s.loan_id=l.loan_id);

CREATE OR REPLACE FUNCTION report_portfolio(p_as_of DATE) RETURNS TABLE(
 product_id INT,title VARCHAR,contracts BIGINT,principal NUMERIC,remaining NUMERIC,
 overdue_contracts BIGINT,overdue_share NUMERIC)
LANGUAGE sql STABLE AS $$
 WITH paid_items AS (
 SELECT schedule_id,SUM(amount) AS paid FROM payment WHERE paid_at<=p_as_of GROUP BY schedule_id
 ), balances AS (
 SELECT l.loan_id,l.product_id,l.amount,SUM(s.amount_due-COALESCE(p.paid,0)) AS remaining,
 BOOL_OR(s.due_date<p_as_of AND s.amount_due>COALESCE(p.paid,0)) AS late
 FROM v_contract l JOIN payment_schedule s USING(loan_id) LEFT JOIN paid_items p USING(schedule_id)
 WHERE l.issue_date<=p_as_of GROUP BY l.loan_id,l.product_id,l.amount
 ), totals AS (
 SELECT product_id,COUNT(*) AS n,SUM(amount) principal,SUM(remaining) remaining,
 COUNT(*) FILTER(WHERE late) AS overdue FROM balances GROUP BY product_id)
 SELECT p.product_id,p.title,COALESCE(t.n,0),COALESCE(t.principal,0),COALESCE(t.remaining,0),
 COALESCE(t.overdue,0),ROUND(COALESCE(t.overdue::numeric/NULLIF(t.n,0),0),4)
 FROM loan_product p LEFT JOIN totals t USING(product_id) ORDER BY p.product_id;
$$;

CREATE VIEW report_employee_rank AS
SELECT employee_id,COUNT(*) AS contracts,SUM(amount) AS principal,
       RANK() OVER(ORDER BY SUM(amount) DESC) AS position
FROM v_contract GROUP BY employee_id;

CREATE VIEW report_payment_running AS
SELECT l.client_id,p.operation_id,p.paid_at,p.amount,
 SUM(p.amount) OVER(PARTITION BY l.client_id ORDER BY p.paid_at,p.operation_id ROWS UNBOUNDED PRECEDING) AS running_total
FROM payment p JOIN payment_schedule s USING(schedule_id) JOIN v_contract l USING(loan_id);

DROP FUNCTION auth_register(text,text,text,text,text,date);
DROP FUNCTION create_client(text,text,text,date,date);
DROP FUNCTION update_client(int,text,text);

CREATE FUNCTION create_client(p_last TEXT,p_first TEXT,p_middle TEXT,p_passport TEXT,p_phone TEXT,p_birth DATE,p_registered DATE)
RETURNS INT LANGUAGE plpgsql AS $$
DECLARE person INT; id INT;
BEGIN
 IF length(trim(p_last))=0 OR length(trim(p_first))=0 OR length(trim(p_passport))=0 THEN RAISE EXCEPTION 'Пустые данные'; END IF;
 INSERT INTO person(last_name,first_name,middle_name,passport,phone,birth_date) VALUES(trim(p_last),trim(p_first),nullif(trim(p_middle),''),p_passport,p_phone,p_birth) RETURNING person_id INTO person;
 INSERT INTO client(person_id,registered_at) VALUES(person,p_registered) RETURNING client_id INTO id;
 RETURN id;
END $$;

CREATE FUNCTION update_client(p_id INT,p_last TEXT,p_first TEXT,p_middle TEXT,p_phone TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
 UPDATE person SET last_name=trim(p_last),first_name=trim(p_first),middle_name=nullif(trim(p_middle),''),phone=p_phone WHERE person_id=(SELECT person_id FROM client WHERE client_id=p_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'Клиент не найден'; END IF;
END $$;

CREATE FUNCTION auth_register(p_email text,p_hash text,p_last text,p_first text,p_middle text,p_passport text,p_phone text,p_birth date)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE new_client integer; new_user bigint;
BEGIN
    new_client := create_client(p_last,p_first,p_middle,p_passport,p_phone,p_birth,current_date);
    INSERT INTO app_user(email,password_hash,role,client_id)
    VALUES(lower(p_email),p_hash,'client',new_client) RETURNING user_id INTO new_user;
    RETURN new_user;
END $$;

GRANT SELECT ON v_contract,v_application,v_person,v_loan_summary,mv_monthly_cashflow,
 report_contracts,report_clients_without_loans,report_repeat_borrowers,report_unpaid_contracts,
 report_employee_rank,report_payment_running TO bank_app;
DO $$
DECLARE f regprocedure;
BEGIN
    FOREACH f IN ARRAY ARRAY[
      'create_client(text,text,text,text,text,date,date)'::regprocedure,
      'update_client(int,text,text,text,text)'::regprocedure,
      'auth_register(text,text,text,text,text,text,text,date)'::regprocedure
    ] LOOP
        EXECUTE format('ALTER FUNCTION %s SECURITY DEFINER', f);
        EXECUTE format('ALTER FUNCTION %s SET search_path = public, pg_temp', f);
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO bank_app', f);
    END LOOP;
END $$;
COMMENT ON SCHEMA public IS 'bank-course-v5';
COMMIT;
