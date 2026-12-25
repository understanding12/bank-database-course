-- Версия 2. Добавляет заявки и пени, сохраняя все строки версии 1.
BEGIN;
-- Старый seed создавал банковский счёт сегодняшней датой, хотя его журнал исторический.
-- Начало учебной истории фиксируем, чтобы загрузка не зависела от дня запуска.
UPDATE account SET opened_at=DATE '2020-01-01' WHERE account_type='bank';
CREATE TABLE loan_application (
    application_id SERIAL PRIMARY KEY,
    client_id INT NOT NULL REFERENCES client ON DELETE RESTRICT ON UPDATE RESTRICT,
    product_id INT NOT NULL REFERENCES loan_product ON DELETE RESTRICT ON UPDATE RESTRICT,
    account_id INT NOT NULL REFERENCES account ON DELETE RESTRICT ON UPDATE RESTRICT,
    amount NUMERIC(14,2) NOT NULL CHECK (amount > 0),
    term_months INT NOT NULL CHECK (term_months BETWEEN 6 AND 300),
    status VARCHAR(10) NOT NULL DEFAULT 'new' CHECK (status IN ('new','approved','rejected')),
    created_at DATE NOT NULL DEFAULT CURRENT_DATE,
    decided_at DATE,
    decided_by INT REFERENCES employee ON DELETE RESTRICT ON UPDATE RESTRICT,
    CHECK ((status='new' AND decided_at IS NULL AND decided_by IS NULL)
        OR (status<>'new' AND decided_at IS NOT NULL AND decided_by IS NOT NULL)),
    CHECK (decided_at IS NULL OR decided_at >= created_at)
);
ALTER TABLE loan ADD COLUMN application_id INT UNIQUE
    REFERENCES loan_application ON DELETE RESTRICT ON UPDATE RESTRICT;
-- Исторические договоры получают одобренные заявки без изменения их PK и платежей.
DO $$ DECLARE l RECORD; a INT; BEGIN
 FOR l IN SELECT * FROM loan ORDER BY loan_id LOOP
  INSERT INTO loan_application(client_id,product_id,account_id,amount,term_months,
                             status,created_at,decided_at,decided_by)
  VALUES(l.client_id,l.product_id,l.account_id,l.amount,l.term_months,'approved',l.issue_date,l.issue_date,l.employee_id)
  RETURNING application_id INTO a;
  UPDATE loan SET application_id=a WHERE loan_id=l.loan_id;
 END LOOP;
END $$;
ALTER TABLE loan ALTER COLUMN application_id SET NOT NULL;

CREATE TABLE penalty (
    penalty_id BIGSERIAL PRIMARY KEY,
    schedule_id INT NOT NULL REFERENCES payment_schedule ON DELETE RESTRICT ON UPDATE RESTRICT,
    accrued_on DATE NOT NULL,
    amount NUMERIC(14,2) NOT NULL CHECK (amount > 0),
    status VARCHAR(10) NOT NULL DEFAULT 'accrued' CHECK (status IN ('accrued','waived')),
    UNIQUE(schedule_id,accrued_on)
);

-- Последний платёж компенсирует копеечное округление. Исторические графики не переписываются.
CREATE OR REPLACE FUNCTION generate_schedule(p_loan_id INT) RETURNS VOID AS $$
 INSERT INTO payment_schedule(loan_id,payment_no,due_date,amount_due)
 SELECT l.loan_id,n,(l.issue_date+make_interval(months=>n))::date,
 CASE WHEN n=l.term_months
 THEN ROUND(l.amount*(1+l.rate/100*l.term_months/12.0),2)
      -ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2)*(l.term_months-1)
 ELSE ROUND(l.amount*(1+l.rate/100*l.term_months/12.0)/l.term_months,2) END
 FROM loan l CROSS JOIN LATERAL generate_series(1,l.term_months) n
 WHERE l.loan_id=p_loan_id;
$$ LANGUAGE sql;

CREATE FUNCTION check_application() RETURNS trigger LANGUAGE plpgsql AS $$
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
CREATE TRIGGER trg_application BEFORE INSERT OR UPDATE ON loan_application
FOR EACH ROW EXECUTE FUNCTION check_application();

CREATE FUNCTION check_approved_application() RETURNS trigger LANGUAGE plpgsql AS $$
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
CREATE TRIGGER trg_approved_application BEFORE INSERT OR UPDATE ON loan
FOR EACH ROW EXECUTE FUNCTION check_approved_application();

-- Единый порядок блокировок счетов предотвращает взаимную блокировку встречных переводов.
CREATE FUNCTION post_transfer(p_from INT,p_to INT,p_amount NUMERIC,p_type TEXT,
 p_on DATE,p_note TEXT DEFAULT '',p_employee INT DEFAULT NULL) RETURNS BIGINT
LANGUAGE plpgsql AS $$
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

-- Запрет пустой денежной операции и менее двух проводок проверяется при COMMIT.
CREATE FUNCTION check_operation_complete() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE n INT; s NUMERIC;
BEGIN
 SELECT COUNT(*),COALESCE(SUM(amount_delta),0) INTO n,s FROM ledger_entry WHERE operation_id=NEW.operation_id;
 IF n<2 OR s<>0 THEN RAISE EXCEPTION 'Операция % должна иметь минимум две сбалансированные проводки',NEW.operation_id; END IF;
 RETURN NULL;
END $$;
CREATE CONSTRAINT TRIGGER trg_operation_complete AFTER INSERT ON bank_operation
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_operation_complete();

-- Выдача совместима с прежней сигнатурой, но теперь требует уже одобренную заявку.
CREATE OR REPLACE FUNCTION issue_loan(p_client_id INT,p_employee_id INT,p_product_id INT,
 p_account_id INT,p_amount NUMERIC,p_rate NUMERIC,p_term_months INT,p_issue_date DATE DEFAULT CURRENT_DATE)
RETURNS INT LANGUAGE plpgsql AS $$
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

CREATE FUNCTION submit_application(p_client INT,p_product INT,p_account INT,p_amount NUMERIC,
 p_term INT,p_on DATE DEFAULT CURRENT_DATE) RETURNS INT LANGUAGE plpgsql AS $$
DECLARE id INT;
BEGIN
 INSERT INTO loan_application(client_id,product_id,account_id,amount,term_months,created_at)
 VALUES(p_client,p_product,p_account,p_amount,p_term,p_on) RETURNING application_id INTO id;
 RETURN id;
END $$;

CREATE FUNCTION decide_application(p_id INT,p_employee INT,p_approve BOOLEAN,p_rate NUMERIC,
 p_on DATE DEFAULT CURRENT_DATE) RETURNS INT LANGUAGE plpgsql AS $$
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

CREATE OR REPLACE PROCEDURE make_payment(p_loan_id INT,p_amount NUMERIC,p_paid_at DATE DEFAULT CURRENT_DATE)
LANGUAGE plpgsql AS $$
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

-- Авансовое погашение договорной суммы, без пересчёта процентов и без изменения графика.
CREATE PROCEDURE repay_early(p_id INT,p_amount NUMERIC,p_on DATE DEFAULT CURRENT_DATE)
LANGUAGE plpgsql AS $$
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

CREATE FUNCTION deposit(p_account INT,p_amount NUMERIC,p_on DATE DEFAULT CURRENT_DATE)
RETURNS BIGINT LANGUAGE plpgsql AS $$
DECLARE bank_id INT;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM account WHERE account_id=p_account AND account_type='client') THEN
    RAISE EXCEPTION 'Нужен клиентский счёт'; END IF;
 SELECT account_id INTO bank_id FROM account WHERE account_type='bank' ORDER BY account_id LIMIT 1;
 RETURN post_transfer(bank_id,p_account,p_amount,'deposit',p_on,'Учебное пополнение внешними средствами');
END $$;

CREATE FUNCTION transfer(p_from INT,p_to INT,p_amount NUMERIC,p_on DATE DEFAULT CURRENT_DATE)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
 IF (SELECT COUNT(*) FROM account WHERE account_id IN(p_from,p_to) AND account_type='client')<>2 THEN
    RAISE EXCEPTION 'Перевод допускается между разными клиентскими счетами'; END IF;
 RETURN post_transfer(p_from,p_to,p_amount,'transfer',p_on,'Перевод между клиентскими счетами');
END $$;

CREATE FUNCTION accrue_penalties(p_on DATE DEFAULT CURRENT_DATE) RETURNS INT LANGUAGE plpgsql AS $$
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

CREATE FUNCTION run_daily(p_on DATE DEFAULT CURRENT_DATE) RETURNS JSONB LANGUAGE plpgsql AS $$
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

CREATE OR REPLACE FUNCTION audit_row() RETURNS trigger AS $$
DECLARE o JSONB; n JSONB;
BEGIN
 IF TG_OP<>'INSERT' THEN o:=to_jsonb(OLD); END IF;
 IF TG_OP<>'DELETE' THEN n:=to_jsonb(NEW); END IF;
 IF TG_OP='UPDATE' AND o=n THEN RETURN NULL; END IF;
 INSERT INTO audit_log(table_name,operation,row_id,old_data,new_data,changed_by)
 VALUES(TG_TABLE_NAME,TG_OP,COALESCE(n,o)->>TG_ARGV[0],o,n,
 COALESCE(NULLIF(current_setting('app.actor',true),''),session_user));
 RETURN NULL;
END $$ LANGUAGE plpgsql;
-- Эти индексы нужны для ограничений и операционных функций уже до замеров аналитики.
CREATE INDEX idx_ledger_operation ON ledger_entry(operation_id);
CREATE INDEX idx_payment_schedule ON payment(schedule_id);
CREATE INDEX idx_schedule_loan ON payment_schedule(loan_id);
COMMIT;
