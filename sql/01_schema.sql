CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;

CREATE TABLE account (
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

CREATE SEQUENCE account_account_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE account_account_id_seq OWNED BY account.account_id;

CREATE TABLE app_session (
    token_hash character(64) NOT NULL,
    user_id bigint NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    CONSTRAINT app_session_check CHECK ((expires_at > created_at))
);

CREATE TABLE app_user (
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

ALTER TABLE app_user ALTER COLUMN user_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME app_user_user_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

CREATE TABLE audit_log (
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

CREATE SEQUENCE audit_log_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE audit_log_audit_id_seq OWNED BY audit_log.audit_id;

CREATE TABLE bank_operation (
    operation_id bigint NOT NULL,
    operation_type character varying(20) NOT NULL,
    employee_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    note text,
    CONSTRAINT bank_operation_operation_type_check CHECK (((operation_type)::text = ANY ((ARRAY['loan_disbursement'::character varying, 'loan_payment'::character varying, 'deposit'::character varying, 'transfer'::character varying])::text[])))
);

CREATE SEQUENCE bank_operation_operation_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE bank_operation_operation_id_seq OWNED BY bank_operation.operation_id;

CREATE TABLE client (
    client_id integer NOT NULL,
    person_id integer NOT NULL,
    registered_at date DEFAULT CURRENT_DATE NOT NULL
);

CREATE SEQUENCE client_client_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE client_client_id_seq OWNED BY client.client_id;

CREATE TABLE employee (
    employee_id integer NOT NULL,
    person_id integer NOT NULL,
    hired_at date DEFAULT CURRENT_DATE NOT NULL,
    salary numeric(10,2) NOT NULL,
    fired_at date,
    CONSTRAINT employee_fired_check CHECK (((fired_at IS NULL) OR (fired_at >= hired_at))),
    CONSTRAINT employee_salary_check CHECK ((salary > (0)::numeric))
);

CREATE SEQUENCE employee_employee_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE employee_employee_id_seq OWNED BY employee.employee_id;

CREATE TABLE ledger_entry (
    entry_id bigint NOT NULL,
    operation_id bigint NOT NULL,
    account_id integer NOT NULL,
    amount_delta numeric(14,2) NOT NULL,
    CONSTRAINT ledger_entry_amount_delta_check CHECK ((amount_delta <> (0)::numeric))
);

CREATE SEQUENCE ledger_entry_entry_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE ledger_entry_entry_id_seq OWNED BY ledger_entry.entry_id;

CREATE TABLE loan (
    loan_id integer NOT NULL,
    rate numeric(5,2) NOT NULL,
    issue_date date DEFAULT CURRENT_DATE NOT NULL,
    status character varying(10) DEFAULT 'active'::character varying NOT NULL,
    application_id integer NOT NULL,
    CONSTRAINT loan_rate_check CHECK (((rate >= (0)::numeric) AND (rate <= (40)::numeric))),
    CONSTRAINT loan_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'overdue'::character varying, 'closed'::character varying])::text[])))
);

CREATE TABLE loan_application (
    application_id integer NOT NULL,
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

CREATE SEQUENCE loan_application_application_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE loan_application_application_id_seq OWNED BY loan_application.application_id;

CREATE TABLE loan_balance (
    loan_id integer NOT NULL,
    total_due numeric(14,2) NOT NULL,
    paid numeric(14,2) DEFAULT 0 NOT NULL,
    CONSTRAINT loan_balance_check CHECK (((paid >= (0)::numeric) AND (paid <= total_due))),
    CONSTRAINT loan_balance_total_due_check CHECK ((total_due > (0)::numeric))
);

CREATE TABLE loan_borrower (
    loan_id integer NOT NULL,
    client_id integer NOT NULL,
    role character varying(20) NOT NULL,
    CONSTRAINT loan_borrower_role_check CHECK (((role)::text = ANY ((ARRAY['co_borrower'::character varying, 'guarantor'::character varying])::text[])))
);

CREATE SEQUENCE loan_loan_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE loan_loan_id_seq OWNED BY loan.loan_id;

CREATE TABLE loan_product (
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

CREATE SEQUENCE loan_product_product_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE loan_product_product_id_seq OWNED BY loan_product.product_id;

CREATE TABLE payment (
    schedule_id integer NOT NULL,
    paid_at date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric(14,2) NOT NULL,
    operation_id bigint NOT NULL,
    CONSTRAINT payment_amount_check CHECK ((amount > (0)::numeric))
);

CREATE TABLE payment_schedule (
    schedule_id integer NOT NULL,
    loan_id integer NOT NULL,
    payment_no integer NOT NULL,
    due_date date NOT NULL,
    amount_due numeric(14,2) NOT NULL,
    CONSTRAINT payment_schedule_amount_due_check CHECK ((amount_due > (0)::numeric)),
    CONSTRAINT payment_schedule_payment_no_check CHECK ((payment_no > 0))
);

CREATE SEQUENCE payment_schedule_schedule_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE payment_schedule_schedule_id_seq OWNED BY payment_schedule.schedule_id;

CREATE TABLE penalty (
    schedule_id integer NOT NULL,
    accrued_on date NOT NULL,
    amount numeric(14,2) NOT NULL,
    status character varying(10) DEFAULT 'accrued'::character varying NOT NULL,
    CONSTRAINT penalty_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT penalty_status_check CHECK (((status)::text = ANY ((ARRAY['accrued'::character varying, 'waived'::character varying])::text[])))
);

CREATE TABLE person (
    person_id integer NOT NULL,
    passport character varying(20) NOT NULL,
    phone character varying(20),
    birth_date date NOT NULL,
    last_name text NOT NULL,
    first_name text NOT NULL,
    middle_name text,
    CONSTRAINT given_name_present CHECK (((length(btrim(first_name)) >= 1) AND (length(btrim(first_name)) <= 150))),
    CONSTRAINT patronymic_present CHECK (((length(btrim(middle_name)) >= 1) AND (length(btrim(middle_name)) <= 150))),
    CONSTRAINT person_birth_date_check CHECK ((birth_date > '1900-01-01'::date)),
    CONSTRAINT person_phone_11 CHECK (((phone)::text ~ '^(\+7|8)[0-9]{10}$'::text)),
    CONSTRAINT surname_present CHECK (((length(btrim(last_name)) >= 1) AND (length(btrim(last_name)) <= 150)))
);

CREATE SEQUENCE person_person_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE person_person_id_seq OWNED BY person.person_id;

CREATE TABLE product_rate (
    rate_id integer NOT NULL,
    product_id integer NOT NULL,
    max_rate numeric(5,2) NOT NULL,
    valid_from date NOT NULL,
    valid_to date,
    CONSTRAINT product_rate_check CHECK (((valid_to IS NULL) OR (valid_to > valid_from))),
    CONSTRAINT product_rate_max_rate_check CHECK (((max_rate >= (0)::numeric) AND (max_rate <= (40)::numeric)))
);

CREATE SEQUENCE product_rate_rate_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE product_rate_rate_id_seq OWNED BY product_rate.rate_id;

ALTER TABLE ONLY account ALTER COLUMN account_id SET DEFAULT nextval('account_account_id_seq'::regclass);

ALTER TABLE ONLY audit_log ALTER COLUMN audit_id SET DEFAULT nextval('audit_log_audit_id_seq'::regclass);

ALTER TABLE ONLY bank_operation ALTER COLUMN operation_id SET DEFAULT nextval('bank_operation_operation_id_seq'::regclass);

ALTER TABLE ONLY client ALTER COLUMN client_id SET DEFAULT nextval('client_client_id_seq'::regclass);

ALTER TABLE ONLY employee ALTER COLUMN employee_id SET DEFAULT nextval('employee_employee_id_seq'::regclass);

ALTER TABLE ONLY ledger_entry ALTER COLUMN entry_id SET DEFAULT nextval('ledger_entry_entry_id_seq'::regclass);

ALTER TABLE ONLY loan ALTER COLUMN loan_id SET DEFAULT nextval('loan_loan_id_seq'::regclass);

ALTER TABLE ONLY loan_application ALTER COLUMN application_id SET DEFAULT nextval('loan_application_application_id_seq'::regclass);

ALTER TABLE ONLY loan_product ALTER COLUMN product_id SET DEFAULT nextval('loan_product_product_id_seq'::regclass);

ALTER TABLE ONLY payment_schedule ALTER COLUMN schedule_id SET DEFAULT nextval('payment_schedule_schedule_id_seq'::regclass);

ALTER TABLE ONLY person ALTER COLUMN person_id SET DEFAULT nextval('person_person_id_seq'::regclass);

ALTER TABLE ONLY product_rate ALTER COLUMN rate_id SET DEFAULT nextval('product_rate_rate_id_seq'::regclass);

ALTER TABLE ONLY account
    ADD CONSTRAINT account_account_number_key UNIQUE (account_number);

ALTER TABLE ONLY account
    ADD CONSTRAINT account_pkey PRIMARY KEY (account_id);

ALTER TABLE ONLY app_session
    ADD CONSTRAINT app_session_pkey PRIMARY KEY (token_hash);

ALTER TABLE ONLY app_user
    ADD CONSTRAINT app_user_client_id_key UNIQUE (client_id);

ALTER TABLE ONLY app_user
    ADD CONSTRAINT app_user_email_key UNIQUE (email);

ALTER TABLE ONLY app_user
    ADD CONSTRAINT app_user_employee_id_key UNIQUE (employee_id);

ALTER TABLE ONLY app_user
    ADD CONSTRAINT app_user_pkey PRIMARY KEY (user_id);

ALTER TABLE ONLY audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (audit_id);

ALTER TABLE ONLY bank_operation
    ADD CONSTRAINT bank_operation_pkey PRIMARY KEY (operation_id);

ALTER TABLE ONLY client
    ADD CONSTRAINT client_person_id_key UNIQUE (person_id);

ALTER TABLE ONLY client
    ADD CONSTRAINT client_pkey PRIMARY KEY (client_id);

ALTER TABLE ONLY employee
    ADD CONSTRAINT employee_person_id_key UNIQUE (person_id);

ALTER TABLE ONLY employee
    ADD CONSTRAINT employee_pkey PRIMARY KEY (employee_id);

ALTER TABLE ONLY ledger_entry
    ADD CONSTRAINT ledger_entry_pkey PRIMARY KEY (entry_id);

ALTER TABLE ONLY loan
    ADD CONSTRAINT loan_application_id_key UNIQUE (application_id);

ALTER TABLE ONLY loan_application
    ADD CONSTRAINT loan_application_pkey PRIMARY KEY (application_id);

ALTER TABLE ONLY loan_balance
    ADD CONSTRAINT loan_balance_pkey PRIMARY KEY (loan_id);

ALTER TABLE ONLY loan_borrower
    ADD CONSTRAINT loan_borrower_pkey PRIMARY KEY (loan_id, client_id);

ALTER TABLE ONLY loan
    ADD CONSTRAINT loan_pkey PRIMARY KEY (loan_id);

ALTER TABLE ONLY loan_product
    ADD CONSTRAINT loan_product_pkey PRIMARY KEY (product_id);

ALTER TABLE ONLY loan_product
    ADD CONSTRAINT loan_product_product_type_key UNIQUE (product_type);

ALTER TABLE ONLY payment
    ADD CONSTRAINT payment_pkey PRIMARY KEY (operation_id);

ALTER TABLE ONLY payment_schedule
    ADD CONSTRAINT payment_schedule_loan_id_payment_no_key UNIQUE (loan_id, payment_no);

ALTER TABLE ONLY payment_schedule
    ADD CONSTRAINT payment_schedule_pkey PRIMARY KEY (schedule_id);

ALTER TABLE ONLY penalty
    ADD CONSTRAINT penalty_pkey PRIMARY KEY (schedule_id, accrued_on);

ALTER TABLE ONLY person
    ADD CONSTRAINT person_passport_key UNIQUE (passport);

ALTER TABLE ONLY person
    ADD CONSTRAINT person_phone_key UNIQUE (phone);

ALTER TABLE ONLY person
    ADD CONSTRAINT person_pkey PRIMARY KEY (person_id);

ALTER TABLE ONLY product_rate
    ADD CONSTRAINT product_rate_pkey PRIMARY KEY (rate_id);

ALTER TABLE ONLY product_rate
    ADD CONSTRAINT product_rate_product_id_daterange_excl EXCLUDE USING gist (product_id WITH =, daterange(valid_from, valid_to, '[)'::text) WITH &&);

ALTER TABLE ONLY account
    ADD CONSTRAINT account_client_id_fkey FOREIGN KEY (client_id) REFERENCES client(client_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY app_session
    ADD CONSTRAINT app_session_user_id_fkey FOREIGN KEY (user_id) REFERENCES app_user(user_id) ON DELETE CASCADE;

ALTER TABLE ONLY app_user
    ADD CONSTRAINT app_user_client_id_fkey FOREIGN KEY (client_id) REFERENCES client(client_id) ON DELETE RESTRICT;

ALTER TABLE ONLY app_user
    ADD CONSTRAINT app_user_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES employee(employee_id) ON DELETE RESTRICT;

ALTER TABLE ONLY bank_operation
    ADD CONSTRAINT bank_operation_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES employee(employee_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY client
    ADD CONSTRAINT client_person_id_fkey FOREIGN KEY (person_id) REFERENCES person(person_id) ON DELETE RESTRICT;

ALTER TABLE ONLY employee
    ADD CONSTRAINT employee_person_id_fkey FOREIGN KEY (person_id) REFERENCES person(person_id) ON DELETE RESTRICT;

ALTER TABLE ONLY ledger_entry
    ADD CONSTRAINT ledger_entry_account_id_fkey FOREIGN KEY (account_id) REFERENCES account(account_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY ledger_entry
    ADD CONSTRAINT ledger_entry_operation_id_fkey FOREIGN KEY (operation_id) REFERENCES bank_operation(operation_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY loan_application
    ADD CONSTRAINT loan_application_account_id_fkey FOREIGN KEY (account_id) REFERENCES account(account_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY loan_application
    ADD CONSTRAINT loan_application_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES employee(employee_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY loan
    ADD CONSTRAINT loan_application_id_fkey FOREIGN KEY (application_id) REFERENCES loan_application(application_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY loan_application
    ADD CONSTRAINT loan_application_product_id_fkey FOREIGN KEY (product_id) REFERENCES loan_product(product_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY loan_balance
    ADD CONSTRAINT loan_balance_loan_id_fkey FOREIGN KEY (loan_id) REFERENCES loan(loan_id) ON UPDATE RESTRICT ON DELETE CASCADE;

ALTER TABLE ONLY loan_borrower
    ADD CONSTRAINT loan_borrower_client_id_fkey FOREIGN KEY (client_id) REFERENCES client(client_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY loan_borrower
    ADD CONSTRAINT loan_borrower_loan_id_fkey FOREIGN KEY (loan_id) REFERENCES loan(loan_id) ON UPDATE RESTRICT ON DELETE CASCADE;

ALTER TABLE ONLY payment
    ADD CONSTRAINT payment_operation_id_fkey FOREIGN KEY (operation_id) REFERENCES bank_operation(operation_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY payment
    ADD CONSTRAINT payment_schedule_id_fkey FOREIGN KEY (schedule_id) REFERENCES payment_schedule(schedule_id) ON DELETE RESTRICT;

ALTER TABLE ONLY payment_schedule
    ADD CONSTRAINT payment_schedule_loan_id_fkey FOREIGN KEY (loan_id) REFERENCES loan(loan_id) ON DELETE CASCADE;

ALTER TABLE ONLY penalty
    ADD CONSTRAINT penalty_schedule_id_fkey FOREIGN KEY (schedule_id) REFERENCES payment_schedule(schedule_id) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE ONLY product_rate
    ADD CONSTRAINT product_rate_product_id_fkey FOREIGN KEY (product_id) REFERENCES loan_product(product_id) ON UPDATE RESTRICT ON DELETE RESTRICT;
