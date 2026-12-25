CREATE FUNCTION create_client(p_name TEXT,p_passport TEXT,p_phone TEXT,p_birth DATE,p_registered DATE)
RETURNS INT LANGUAGE plpgsql AS $$
DECLARE person INT; id INT;
BEGIN
 IF length(trim(p_name))=0 OR length(trim(p_passport))=0 THEN RAISE EXCEPTION 'Пустые данные'; END IF;
 INSERT INTO person(full_name,passport,phone,birth_date) VALUES(p_name,p_passport,p_phone,p_birth) RETURNING person_id INTO person;
 INSERT INTO client(person_id,registered_at) VALUES(person,p_registered) RETURNING client_id INTO id;
 RETURN id;
END $$;
CREATE FUNCTION update_client(p_id INT,p_name TEXT,p_phone TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
 UPDATE person SET full_name=p_name,phone=p_phone WHERE person_id=(SELECT person_id FROM client WHERE client_id=p_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'Клиент не найден'; END IF;
END $$;
CREATE FUNCTION delete_client(p_id INT) RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE id INT;
BEGIN
 DELETE FROM client WHERE client_id=p_id RETURNING person_id INTO id;
 IF id IS NULL THEN RAISE EXCEPTION 'Клиент не найден'; END IF;
 DELETE FROM person WHERE person_id=id AND NOT EXISTS(SELECT 1 FROM employee WHERE person_id=id);
END $$;
CREATE FUNCTION open_account(p_client INT,p_number TEXT,p_on DATE) RETURNS INT LANGUAGE plpgsql AS $$
DECLARE id INT;
BEGIN
 IF p_on<(SELECT registered_at FROM client WHERE client_id=p_client) THEN RAISE EXCEPTION 'Счёт раньше регистрации'; END IF;
 INSERT INTO account(account_number,account_type,client_id,opened_at)
 VALUES(p_number,'client',p_client,p_on) RETURNING account_id INTO id;RETURN id;
END $$;
CREATE FUNCTION update_account(p_id INT,p_number TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
 UPDATE account SET account_number=p_number WHERE account_id=p_id AND account_type='client';
 IF NOT FOUND THEN RAISE EXCEPTION 'Клиентский счёт не найден'; END IF;
END $$;
CREATE FUNCTION delete_account(p_id INT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
 DELETE FROM account WHERE account_id=p_id AND account_type='client' AND balance=0;
 IF NOT FOUND THEN RAISE EXCEPTION 'Удаляется только пустой клиентский счёт'; END IF;
END $$;
CREATE FUNCTION update_application(p_id INT,p_amount NUMERIC,p_term INT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
 UPDATE loan_application SET amount=p_amount,term_months=p_term WHERE application_id=p_id AND status='new';
 IF NOT FOUND THEN RAISE EXCEPTION 'Новая заявка не найдена'; END IF;
END $$;
CREATE FUNCTION delete_application(p_id INT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
 DELETE FROM loan_application WHERE application_id=p_id AND status='new';
 IF NOT FOUND THEN RAISE EXCEPTION 'Удаляется только новая заявка'; END IF;
END $$;
