-- Миграция: причина отказа по кредитной заявке (повторный запуск безопасен).
BEGIN;
ALTER TABLE loan_application ADD COLUMN IF NOT EXISTS rejection_reason text;

CREATE OR REPLACE FUNCTION reject_application(p_id int, p_employee int, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF btrim(coalesce(p_reason, '')) = '' THEN
        RAISE EXCEPTION 'Укажите причину отказа';
    END IF;
    UPDATE loan_application SET rejection_reason = btrim(p_reason)
     WHERE application_id = p_id AND status = 'new';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Новая заявка не найдена';
    END IF;
    PERFORM decide_application(p_id, p_employee, false, 0, CURRENT_DATE);
END $$;

REVOKE ALL ON FUNCTION reject_application(int, int, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION reject_application(int, int, text) TO bank_app;
-- Рассрочка не больше 300 000 ₽ для заявок с 24.12.2026; прежние договоры не меняются.
CREATE OR REPLACE FUNCTION check_installment_limit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.status = 'new' AND NEW.amount = OLD.amount AND NEW.product_id = OLD.product_id THEN
            RETURN NEW;
        END IF;
    END IF;
    IF NEW.created_at >= DATE '2026-12-24' AND NEW.amount > 300000
       AND EXISTS (SELECT 1 FROM loan_product
                    WHERE product_id = NEW.product_id AND product_type = 'installment') THEN
        RAISE EXCEPTION 'Сумма рассрочки не может превышать 300 000 ₽';
    END IF;
    -- Ипотека: не старше 55 лет полных на дату заявки.
    IF NEW.created_at >= DATE '2026-12-24'
       AND EXISTS (SELECT 1 FROM loan_product
                    WHERE product_id = NEW.product_id AND product_type = 'mortgage')
       AND EXISTS (SELECT 1 FROM client c JOIN person p USING (person_id)
                    WHERE c.client_id = NEW.client_id
                      AND date_part('year', age(NEW.created_at, p.birth_date)) > 55) THEN
        RAISE EXCEPTION 'Ипотека недоступна клиентам старше 55 лет';
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_installment_limit ON loan_application;
CREATE TRIGGER trg_installment_limit BEFORE INSERT OR UPDATE ON loan_application
FOR EACH ROW WHEN (NEW.status <> 'rejected')
EXECUTE FUNCTION check_installment_limit();
-- Телефон строго из 11 цифр; два ошибочных номера из контрольных строк исправляются.
UPDATE person SET phone = '+79268964690' WHERE phone = '+7926896469';
UPDATE person SET phone = '+79802886745' WHERE phone = '+7980288674555';
ALTER TABLE person DROP CONSTRAINT IF EXISTS person_phone_11;
ALTER TABLE person ADD CONSTRAINT person_phone_11
    CHECK (phone ~ '^(\+7|8)[0-9]{10}$') NOT VALID;
COMMIT;
