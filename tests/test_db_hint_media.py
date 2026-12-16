"""
Комплект автотестов базы данных ООО «Хинт Медиа» (pytest):
- целостность схемы, PK/FK/UNIQUE/CHECK;
- триггеры SLA, истории воронки и неизменяемости audit_log;
- RBAC-разграничение прав, RLS, блокировка по неверному паролю, политика паролей;
- защита от SQL-инъекций и резервное копирование с верификацией.
"""

from __future__ import annotations

import sqlite3
import sys
from pathlib import Path

import pytest

BASE_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BASE_DIR / "app"))

import hint_db_admin as hdb  # noqa: E402


@pytest.fixture()
def db_env(tmp_path: Path):
    db_file = tmp_path / "test_hint_media.db"
    sql_dir = BASE_DIR / "sql"
    backup_dir = tmp_path / "backups"
    hdb.init_database(db_file, sql_dir)
    conn = hdb.connect_db(db_file)
    try:
        yield conn, db_file, backup_dir
    finally:
        conn.close()


def test_schema_objects_and_integrity(db_env):
    conn, _, _ = db_env
    assert conn.execute("PRAGMA integrity_check;").fetchone()[0] == "ok"
    assert conn.execute("PRAGMA foreign_key_check;").fetchall() == []
    tables = conn.execute(
        "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"
    ).fetchone()[0]
    views = conn.execute("SELECT COUNT(*) FROM sqlite_master WHERE type='view'").fetchone()[0]
    triggers = conn.execute("SELECT COUNT(*) FROM sqlite_master WHERE type='trigger'").fetchone()[0]
    assert tables == 16
    assert views == 6
    assert triggers == 8


def test_foreign_key_and_check_constraints(db_env):
    conn, _, _ = db_env
    with pytest.raises(sqlite3.IntegrityError):
        conn.execute(
            "INSERT INTO clients (company_name, inn, industry, contact_person, contact_phone, contact_email) "
            "VALUES ('Тест', '123', 'IT', 'Иван', '+7900', 'a@b.ru')"
        )
    with pytest.raises(sqlite3.IntegrityError):
        conn.execute(
            "INSERT INTO leads (lead_code, client_id, source_id, manager_id, priority, stage, expected_budget_rub) "
            "VALUES ('HM-BAD-1', 9999, 1, 3, 'high', 'new', 100000)"
        )
    with pytest.raises(sqlite3.IntegrityError):
        conn.execute(
            "INSERT INTO leads (lead_code, client_id, source_id, manager_id, priority, stage, expected_budget_rub, loss_reason) "
            "VALUES ('HM-BAD-2', 1, 1, 3, 'high', 'lost', 100000, NULL)"
        )


def test_trigger_calculates_sla_and_queues_mail(db_env):
    conn, _, _ = db_env
    with conn:
        conn.execute(
            "INSERT INTO leads (lead_code, client_id, source_id, manager_id, priority, stage, expected_budget_rub, created_at) "
            "VALUES ('HM-2026-099', 1, 1, 3, 'critical', 'new', 500000, '2026-06-30 12:00:00')"
        )
    lead = conn.execute("SELECT sla_deadline_at FROM leads WHERE lead_code = 'HM-2026-099'").fetchone()
    assert lead["sla_deadline_at"] == "2026-06-30 12:15:00"
    mail = conn.execute("SELECT subject FROM mail_queue WHERE subject LIKE '%HM-2026-099%'").fetchone()
    assert mail is not None


def test_brief_budget_trigger_rejects_excess(db_env):
    conn, _, _ = db_env
    with pytest.raises(sqlite3.IntegrityError, match="ERR_BRIEF_BUDGET"):
        conn.execute(
            "UPDATE client_briefs SET approval_status='approved', approved_budget=9999999 WHERE lead_id=3"
        )


def test_audit_log_is_immutable(db_env):
    conn, _, _ = db_env
    with pytest.raises(sqlite3.IntegrityError, match="SEC_AUDIT_IMMUTABLE"):
        conn.execute("DELETE FROM audit_log WHERE audit_id = 1")
    with pytest.raises(sqlite3.IntegrityError, match="SEC_AUDIT_IMMUTABLE"):
        conn.execute("UPDATE audit_log SET details='tampered' WHERE audit_id = 1")


def test_password_policy_and_account_lockout(db_env):
    conn, _, _ = db_env
    admin_ctx = hdb.SessionContext(1, "j.bekmirzaev", "admin_db", 5)
    with pytest.raises(hdb.SecurityViolationError):
        hdb.register_employee(conn, admin_ctx, "t.user", "Тестов Тест Тестович", "t.user@hintmedia.ru", "SALES", "account_mgr", "short")
    with pytest.raises(hdb.SecurityViolationError):
        hdb.register_employee(conn, admin_ctx, "t.user", "Тестов Тест Тестович", "t.user@hintmedia.ru", "SALES", "account_mgr", "t.user_2026!A")

    hdb.register_employee(conn, admin_ctx, "t.user", "Тестов Тест Тестович", "t.user@hintmedia.ru", "SALES", "account_mgr", "StrongPass#2026")
    ctx = hdb.authenticate_user(conn, "t.user", "StrongPass#2026")
    assert ctx.role_code == "account_mgr"

    for _ in range(3):
        with pytest.raises(hdb.SecurityViolationError):
            hdb.authenticate_user(conn, "t.user", "WrongPass#1")

    locked_row = conn.execute("SELECT is_locked, failed_attempts FROM employees WHERE login='t.user'").fetchone()
    assert locked_row["is_locked"] == 1
    assert locked_row["failed_attempts"] == 3
    with pytest.raises(hdb.SecurityViolationError, match="заблокирована"):
        hdb.authenticate_user(conn, "t.user", "StrongPass#2026")


def test_rbac_and_rls_enforcement(db_env):
    conn, _, _ = db_env
    analyst = hdb.SessionContext(6, "v.morozov", "analyst_ro", 5)
    res = hdb.search_leads_safe(conn, analyst, query_text="HM-2026")
    assert len(res) > 0
    assert "company_masked" in res[0]
    assert res[0]["company_masked"].endswith("***")

    with pytest.raises(hdb.SecurityViolationError):
        hdb.advance_lead_stage(conn, analyst, "HM-2026-014", "qualified")

    # Менеджер Орлова (id=3) не может менять чужой лид HM-2026-014 (менеджер id=5)
    mgr_orlova = hdb.SessionContext(3, "m.orlova", "account_mgr", 1)
    with pytest.raises(hdb.SecurityViolationError, match="RLS"):
        hdb.advance_lead_stage(conn, mgr_orlova, "HM-2026-014", "qualified")

    # Но свой лид HM-2026-016 переводит корректно
    updated = hdb.advance_lead_stage(conn, mgr_orlova, "HM-2026-016", "qualified")
    assert updated["stage"] == "qualified"


def test_grant_and_revoke_privileges(db_env):
    conn, _, _ = db_env
    admin_ctx = hdb.SessionContext(1, "j.bekmirzaev", "admin_db", 5)
    assert not hdb.check_permission(conn, "analyst_ro", "clients", "SELECT")
    hdb.grant_or_revoke_permission(conn, admin_ctx, "analyst_ro", "clients", "SELECT", grant=True)
    assert hdb.check_permission(conn, "analyst_ro", "clients", "SELECT")
    hdb.grant_or_revoke_permission(conn, admin_ctx, "analyst_ro", "clients", "SELECT", grant=False)
    assert not hdb.check_permission(conn, "analyst_ro", "clients", "SELECT")


def test_sql_injection_protection(db_env):
    conn, _, _ = db_env
    admin_ctx = hdb.SessionContext(1, "j.bekmirzaev", "admin_db", 5)
    rows = hdb.search_leads_safe(conn, admin_ctx, query_text="'; DROP TABLE leads; --")
    assert rows == []
    with pytest.raises(hdb.BusinessRuleError):
        hdb.search_leads_safe(conn, admin_ctx, sort_by="1; DROP TABLE leads")
    assert conn.execute("SELECT COUNT(*) FROM leads").fetchone()[0] == 16


def test_explain_query_plan_uses_index(db_env):
    conn, _, _ = db_env
    plan = " ".join(
        r["detail"]
        for r in conn.execute(
            "EXPLAIN QUERY PLAN SELECT lead_id, lead_code FROM leads WHERE stage='proposal' AND manager_id=4 ORDER BY expected_budget_rub DESC"
        ).fetchall()
    )
    assert "USING INDEX" in plan or "idx_leads_stage_manager" in plan


def test_backup_and_vacuum_verification(db_env):
    conn, db_file, backup_dir = db_env
    admin_ctx = hdb.SessionContext(1, "j.bekmirzaev", "admin_db", 5)
    res = hdb.create_verified_backup(db_file, backup_dir, admin_ctx)
    assert res["online_integrity"] == "ok"
    assert res["vacuum_integrity"] == "ok"
    assert res["leads_match"] is True
    assert len(res["online_sha256"]) == 64
