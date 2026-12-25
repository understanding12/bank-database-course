-- Версия 2. Выполнить целиком; все изменения откатываются.
BEGIN;
DO $$
DECLARE id INT; acc INT; app INT; contract INT; total NUMERIC; before_count BIGINT;
BEGIN
 id:=create_client('Демонстрационный Клиент','DEMO-ONLY-20261115',NULL,DATE '1980-01-01',DATE '2020-01-01');
 acc:=open_account(id,'DEMOACC20261115',DATE '2020-01-01');
 app:=submit_application(id,1,acc,200000,24,DATE '2026-01-01');
 contract:=decide_application(app,1,true,20,DATE '2026-01-01');
 SELECT SUM(amount_due) INTO total FROM payment_schedule WHERE loan_id=contract;
 IF total<>280000 THEN RAISE EXCEPTION 'Сумма графика неверна'; END IF;
 RAISE NOTICE 'Заявка %, договор %, график %',app,contract,total;
 CALL make_payment(contract,1000,DATE '2026-02-01');
 SELECT COUNT(*) INTO before_count FROM bank_operation;
 BEGIN
  CALL make_payment(contract,999999,DATE '2026-02-01');
  RAISE EXCEPTION 'Ожидаемый отказ не произошёл' USING ERRCODE='XX000';
 EXCEPTION WHEN raise_exception THEN RAISE NOTICE 'Превышение платежа отклонено';
 END;
 IF before_count<>(SELECT COUNT(*) FROM bank_operation) THEN RAISE EXCEPTION 'Частичный результат ошибки'; END IF;
 PERFORM deposit(acc,300000,DATE '2026-02-01');
 CALL repay_early(contract,total-1000,DATE '2026-02-01');
 IF (SELECT status FROM loan WHERE loan_id=contract)<>'closed' THEN RAISE EXCEPTION 'Договор не закрыт'; END IF;
 RAISE NOTICE 'Проверены выдача, платёж, отказ и авансовое погашение';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
