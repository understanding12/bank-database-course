-- Роль создаёт scripts/bootstrap.py. Пароль не находится в SQL.
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM bank_app;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM bank_app;
GRANT USAGE ON SCHEMA public TO bank_app;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO bank_app;
-- Денежные таблицы доступны для изменения лишь через доверенные функции.
DO $$ DECLARE f RECORD; BEGIN
 FOR f IN SELECT p.oid::regprocedure AS signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname='public' AND p.proname=ANY(ARRAY[
 'submit_application','decide_application','make_payment','repay_early','deposit','transfer',
 'run_daily','refresh_analytics','create_client','update_client','delete_client',
 'open_account','update_account','delete_account','update_application','delete_application']) LOOP
 EXECUTE format('ALTER ROUTINE %s SECURITY DEFINER',f.signature);
 EXECUTE format('ALTER ROUTINE %s SET search_path = public, pg_temp',f.signature);
 EXECUTE format('REVOKE ALL ON ROUTINE %s FROM PUBLIC',f.signature);
 EXECUTE format('GRANT EXECUTE ON ROUTINE %s TO bank_app',f.signature);
 END LOOP;
END $$;
REVOKE EXECUTE ON FUNCTION issue_loan(INT,INT,INT,INT,NUMERIC,NUMERIC,INT,DATE),
 post_transfer(INT,INT,NUMERIC,TEXT,DATE,TEXT,INT),generate_schedule(INT),accrue_penalties(DATE),mark_overdue_loans(DATE)
 FROM PUBLIC,bank_app;
