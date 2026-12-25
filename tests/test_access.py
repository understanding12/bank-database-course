import psycopg
import pytest


def test_runtime_role_permissions(c):
    owner, superuser, create_db, create_role, create_schema = c.execute(
        """SELECT pg_has_role(r.oid,d.datdba,'USAGE'),r.rolsuper,r.rolcreatedb,
                  r.rolcreaterole,has_schema_privilege(r.oid,'public','CREATE')
           FROM pg_roles r JOIN pg_database d ON d.datname=current_database()
           WHERE r.rolname='bank_app'"""
    ).fetchone()
    assert not any((owner, superuser, create_db, create_role, create_schema))
    writable = c.execute(
        """SELECT relname FROM pg_class WHERE relnamespace='public'::regnamespace
           AND relkind='r' AND (has_table_privilege('bank_app',oid,'INSERT,UPDATE,DELETE,TRUNCATE')
             OR pg_has_role('bank_app',relowner,'USAGE'))"""
    ).fetchall()
    assert writable == []
    assert c.execute(
        """SELECT has_table_privilege('bank_app','app_user','SELECT'),
                  has_table_privilege('bank_app','app_session','SELECT'),
                  has_function_privilege('bank_app','transfer(int,int,numeric,date)','EXECUTE')"""
    ).fetchone() == (False, False, True)


def test_ddl_is_denied_in_disposable_schema(c):
    c.execute("CREATE TABLE public.access_probe (id integer PRIMARY KEY)")
    with pytest.raises(psycopg.errors.InsufficientPrivilege), c.transaction():
        c.execute("SET LOCAL ROLE bank_app")
        c.execute("DROP TABLE public.access_probe")
    assert c.execute("SELECT to_regclass('public.access_probe')").fetchone()[0] is not None
