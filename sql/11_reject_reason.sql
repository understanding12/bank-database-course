BEGIN;

ALTER TABLE loan_application ADD COLUMN IF NOT EXISTS rejection_reason text;

CREATE OR REPLACE FUNCTION reject_application(p_id int, p_employee int, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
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

REVOKE ALL ON FUNCTION reject_application(int, int, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION reject_application(int, int, text) TO bank_app;

-- Условия применяются к новым заявкам с даты изменения правил.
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
        WHERE c.client_id = NEW.client_id
          AND EXTRACT(YEAR FROM age(NEW.created_at, p.birth_date)) > 55
    ) THEN
        RAISE EXCEPTION 'Ипотека недоступна клиентам старше 55 лет';
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_installment_limit ON loan_application;
DROP TRIGGER IF EXISTS trg_product_limits ON loan_application;
CREATE TRIGGER trg_product_limits BEFORE INSERT OR UPDATE ON loan_application
FOR EACH ROW EXECUTE FUNCTION check_product_limits();

UPDATE person SET phone = '+79268964690' WHERE phone = '+7926896469' AND passport = '4142 978362';
UPDATE person SET phone = '+79802886745' WHERE phone = '+7980288674555' AND passport = '4504 597181';
ALTER TABLE person DROP CONSTRAINT IF EXISTS person_phone_11;
ALTER TABLE person ADD CONSTRAINT person_phone_11
    CHECK (phone ~ '^(\+7|8)[0-9]{10}$') NOT VALID;
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM person WHERE phone !~ '^(\+7|8)[0-9]{10}$') THEN
        ALTER TABLE person VALIDATE CONSTRAINT person_phone_11;
    END IF;
END $$;

COMMENT ON SCHEMA public IS 'bank-course-v4';
COMMIT;
