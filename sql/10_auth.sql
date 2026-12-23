BEGIN;

CREATE TABLE app_user (
    user_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email varchar(254) NOT NULL UNIQUE CHECK (email = lower(email) AND position('@' in email) > 1),
    password_hash text NOT NULL,
    role varchar(10) NOT NULL CHECK (role IN ('client', 'manager', 'admin', 'auditor')),
    client_id integer UNIQUE REFERENCES client ON DELETE RESTRICT,
    employee_id integer UNIQUE REFERENCES employee ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT current_timestamp,
    CHECK ((role = 'client' AND client_id IS NOT NULL AND employee_id IS NULL)
        OR (role = 'manager' AND employee_id IS NOT NULL AND client_id IS NULL)
        OR (role IN ('admin', 'auditor') AND client_id IS NULL AND employee_id IS NULL))
);

CREATE TABLE app_session (
    token_hash char(64) PRIMARY KEY,
    user_id bigint NOT NULL REFERENCES app_user ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT current_timestamp,
    expires_at timestamptz NOT NULL,
    CHECK (expires_at > created_at)
);
CREATE INDEX idx_session_user ON app_session(user_id);
CREATE INDEX idx_session_expiry ON app_session(expires_at);

-- Registration creates a client and credentials in the same transaction.
CREATE FUNCTION auth_register(p_email text,p_hash text,p_name text,p_passport text,p_phone text,p_birth date)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE new_client integer; new_user bigint;
BEGIN
    new_client := create_client(p_name,p_passport,p_phone,p_birth,current_date);
    INSERT INTO app_user(email,password_hash,role,client_id)
    VALUES(lower(p_email),p_hash,'client',new_client) RETURNING user_id INTO new_user;
    RETURN new_user;
END $$;

CREATE FUNCTION auth_credentials(p_email text)
RETURNS TABLE(user_id bigint,password_hash text,role varchar,client_id integer,employee_id integer,email varchar)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT u.user_id,u.password_hash,u.role,u.client_id,u.employee_id,u.email
    FROM app_user u LEFT JOIN employee e USING(employee_id)
    WHERE u.email=lower(p_email) AND (u.role<>'manager' OR
      (e.hired_at<=current_date AND (e.fired_at IS NULL OR e.fired_at>current_date)));
$$;

CREATE FUNCTION auth_session_create(p_user bigint,p_hash text,p_expiry timestamptz)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    DELETE FROM app_session WHERE expires_at<=current_timestamp;
    INSERT INTO app_session(token_hash,user_id,expires_at) VALUES(p_hash,p_user,p_expiry);
END $$;

CREATE FUNCTION auth_session_user(p_hash text)
RETURNS TABLE(user_id bigint,role varchar,client_id integer,employee_id integer,email varchar)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT u.user_id,u.role,u.client_id,u.employee_id,u.email FROM app_session s
    JOIN app_user u USING(user_id) LEFT JOIN employee e USING(employee_id)
    WHERE s.token_hash=p_hash AND s.expires_at>current_timestamp AND (u.role<>'manager' OR
      (e.hired_at<=current_date AND (e.fired_at IS NULL OR e.fired_at>current_date)));
$$;

CREATE FUNCTION auth_session_revoke(p_hash text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DELETE FROM app_session WHERE token_hash=p_hash;
$$;

-- The runtime role never has direct access to either credential table.
REVOKE ALL ON app_user,app_session FROM PUBLIC,bank_app;
REVOKE ALL ON FUNCTION auth_register(text,text,text,text,text,date),auth_credentials(text),
    auth_session_create(bigint,text,timestamptz),auth_session_user(text),auth_session_revoke(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth_register(text,text,text,text,text,date),auth_credentials(text),
    auth_session_create(bigint,text,timestamptz),auth_session_user(text),auth_session_revoke(text) TO bank_app;

COMMENT ON SCHEMA public IS 'bank-course-v3';
COMMIT;
