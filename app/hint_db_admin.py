"""
Модуль администрирования, безопасности, транзакционных процедур и резервного копирования
базы данных учёта лидов, клиентских брифов, воронки продаж и SLA-контроля
ООО «Хинт Медиа» (SQLite 3).
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any


PBKDF2_ITERATIONS = 120_000
MAX_FAILED_ATTEMPTS = 3

ALLOWED_LEAD_SORT_COLUMNS = {
    "lead_code": "l.lead_code",
    "budget": "l.expected_budget_rub",
    "created": "l.created_at",
    "deadline": "l.sla_deadline_at",
    "priority": "l.priority",
}

VALID_STAGE_TRANSITIONS = {
    "new": {"qualified", "lost"},
    "qualified": {"briefing", "proposal", "lost"},
    "briefing": {"proposal", "lost"},
    "proposal": {"won", "lost"},
    "won": set(),
    "lost": {"qualified"},
}


class SecurityViolationError(PermissionError):
    """Ошибка нарушения ролевой политики доступа (RBAC/RLS) или политики паролей."""


class BusinessRuleError(ValueError):
    """Ошибка нарушения бизнес-логики или целостности предметной области."""


@dataclass(frozen=True)
class SessionContext:
    employee_id: int
    login: str
    role_code: str
    department_id: int


def connect_db(db_path: str | Path) -> sqlite3.Connection:
    conn = sqlite3.connect(str(db_path))
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON;")
    conn.execute("PRAGMA busy_timeout = 5000;")
    return conn


def init_database(db_path: str | Path, sql_dir: str | Path) -> dict[str, Any]:
    """Разворачивает схему, индексы, представления, триггеры и seed-данные."""
    db_file = Path(db_path)
    db_file.parent.mkdir(parents=True, exist_ok=True)
    if db_file.exists():
        db_file.unlink()

    sql_root = Path(sql_dir)
    ordered_scripts = [
        "01_schema.sql",
        "02_indexes.sql",
        "03_views.sql",
        "04_triggers.sql",
        "05_seed_data.sql",
    ]
    conn = connect_db(db_file)
    try:
        conn.execute("PRAGMA journal_mode = WAL;")
        for script_name in ordered_scripts:
            script_text = (sql_root / script_name).read_text(encoding="utf-8")
            conn.executescript(script_text)
        conn.commit()
        integrity = conn.execute("PRAGMA integrity_check;").fetchone()[0]
        fk_errors = conn.execute("PRAGMA foreign_key_check;").fetchall()
        tables = [
            r[0]
            for r in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"
            ).fetchall()
        ]
        views = [
            r[0]
            for r in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='view' ORDER BY name"
            ).fetchall()
        ]
        triggers = [
            r[0]
            for r in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='trigger' ORDER BY name"
            ).fetchall()
        ]
        indexes = [
            r[0]
            for r in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='index' AND name NOT LIKE 'sqlite_%' ORDER BY name"
            ).fetchall()
        ]
        return {
            "db_path": str(db_file),
            "integrity": integrity,
            "fk_errors_count": len(fk_errors),
            "tables_count": len(tables),
            "tables": tables,
            "views_count": len(views),
            "triggers_count": len(triggers),
            "indexes_count": len(indexes),
        }
    finally:
        conn.close()


def validate_password_policy(login: str, password: str) -> None:
    """Проверка корпоративной политики паролей ООО «Хинт Медиа»."""
    if len(password) < 10:
        raise SecurityViolationError("Пароль должен содержать не менее 10 символов")
    if login.lower() in password.lower():
        raise SecurityViolationError("Пароль не должен содержать логин пользователя")
    checks = [
        any(c.isupper() for c in password),
        any(c.islower() for c in password),
        any(c.isdigit() for c in password),
        any(c in "!@#$%^&*()-_=+[]{};:,.?/" for c in password),
    ]
    if sum(checks) < 3:
        raise SecurityViolationError(
            "Пароль должен включать минимум 3 категории символов (заглавные, строчные, цифры, спецсимволы)"
        )


def hash_password(password: str, salt_hex: str | None = None) -> tuple[str, str]:
    salt_bytes = bytes.fromhex(salt_hex) if salt_hex else secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt_bytes, PBKDF2_ITERATIONS)
    return digest.hex(), salt_bytes.hex()


def verify_password(password: str, expected_hash: str, salt_hex: str) -> bool:
    actual_hash, _ = hash_password(password, salt_hex)
    return hmac.compare_digest(actual_hash, expected_hash)


def check_permission(conn: sqlite3.Connection, role_code: str, object_name: str, action_type: str) -> bool:
    row = conn.execute(
        """
        SELECT 1
        FROM roles r
        JOIN role_permissions rp ON rp.role_id = r.role_id
        JOIN permissions p ON p.permission_id = rp.permission_id
        WHERE r.role_code = ? AND p.object_name = ? AND p.action_type = ?
        """,
        (role_code, object_name, action_type),
    ).fetchone()
    return row is not None


def require_permission(conn: sqlite3.Connection, ctx: SessionContext, object_name: str, action_type: str) -> None:
    if not check_permission(conn, ctx.role_code, object_name, action_type):
        conn.execute(
            """
            INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
            VALUES (?, 'ACCESS_DENIED', ?, '-', 'ALERT', ?)
            """,
            (
                ctx.login,
                object_name,
                f"Роль {ctx.role_code} попыталась выполнить {action_type} без полномочий",
            ),
        )
        conn.commit()
        raise SecurityViolationError(
            f"Доступ запрещён: роль '{ctx.role_code}' не имеет права {action_type} на объект '{object_name}'"
        )


def register_employee(
    conn: sqlite3.Connection,
    ctx: SessionContext,
    login: str,
    full_name: str,
    email: str,
    department_code: str,
    role_code: str,
    raw_password: str,
    valid_days: int = 180,
) -> int:
    """Транзакционная процедура регистрации пользователя ЛВС/БД с постановкой уведомления в mail_queue."""
    require_permission(conn, ctx, "employees", "ADMIN")
    if not re.fullmatch(r"[a-z0-9._-]{3,32}", login):
        raise BusinessRuleError("Недопустимый формат логина (разрешены [a-z0-9._-], длина 3..32)")
    if not email.endswith("@hintmedia.ru"):
        raise BusinessRuleError("Корпоративный email должен оканчиваться на @hintmedia.ru")
    validate_password_policy(login, raw_password)

    pwd_hash, pwd_salt = hash_password(raw_password)
    expires_at = (date(2026, 7, 1) + timedelta(days=valid_days)).isoformat()

    with conn:
        dept = conn.execute("SELECT department_id FROM departments WHERE dept_code = ?", (department_code,)).fetchone()
        role = conn.execute("SELECT role_id FROM roles WHERE role_code = ?", (role_code,)).fetchone()
        if not dept or not role:
            raise BusinessRuleError("Неизвестный код отдела или роли")

        cur = conn.execute(
            """
            INSERT INTO employees (login, full_name, email, department_id, role_id, password_hash, password_salt, expires_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (login, full_name, email, dept["department_id"], role["role_id"], pwd_hash, pwd_salt, expires_at),
        )
        emp_id = int(cur.lastrowid)

        srv = conn.execute("SELECT server_id FROM mail_servers WHERE status = 'active' ORDER BY server_id LIMIT 1").fetchone()
        if srv:
            conn.execute(
                """
                INSERT INTO mail_queue (server_id, recipient_email, subject, body_text, queue_status)
                VALUES (?, ?, ?, ?, 'queued')
                """,
                (
                    srv["server_id"],
                    email,
                    f"Создана корпоративная учётная запись {login}",
                    f"Сотрудник {full_name} зарегистрирован с ролью {role_code}. Срок действия до {expires_at}.",
                ),
            )
        conn.execute(
            """
            INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
            VALUES (?, 'USER_REGISTERED', 'employees', ?, 'INFO', ?)
            """,
            (ctx.login, login, f"Зарегистрирован пользователь {login} (роль {role_code})"),
        )
    return emp_id


def authenticate_user(conn: sqlite3.Connection, login: str, raw_password: str) -> SessionContext:
    """Аутентификация сотрудника с защитой от перебора (блокировка после 3 ошибок)."""
    row = conn.execute(
        """
        SELECT e.employee_id, e.login, e.role_id, e.department_id, e.password_hash,
               e.password_salt, e.failed_attempts, e.is_locked, e.is_active, e.expires_at,
               r.role_code
        FROM employees e
        JOIN roles r ON r.role_id = e.role_id
        WHERE e.login = ?
        """,
        (login,),
    ).fetchone()
    if not row:
        raise SecurityViolationError("Неверный логин или пароль")
    if row["is_locked"] or not row["is_active"]:
        raise SecurityViolationError(f"Учётная запись '{login}' заблокирована или отключена")

    if not verify_password(raw_password, row["password_hash"], row["password_salt"]):
        new_attempts = int(row["failed_attempts"]) + 1
        should_lock = 1 if new_attempts >= MAX_FAILED_ATTEMPTS else 0
        with conn:
            conn.execute(
                "UPDATE employees SET failed_attempts = ?, is_locked = ? WHERE employee_id = ?",
                (new_attempts, should_lock, row["employee_id"]),
            )
            conn.execute(
                """
                INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
                VALUES (?, 'LOGIN_FAILED', 'employees', ?, ?, ?)
                """,
                (
                    login,
                    login,
                    "ALERT" if should_lock else "WARN",
                    f"Неудачная попытка входа #{new_attempts}; lock={should_lock}",
                ),
            )
        raise SecurityViolationError("Неверный логин или пароль")

    with conn:
        conn.execute("UPDATE employees SET failed_attempts = 0 WHERE employee_id = ?", (row["employee_id"],))
        conn.execute(
            """
            INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
            VALUES (?, 'LOGIN_SUCCESS', 'employees', ?, 'INFO', 'Успешный вход в систему')
            """,
            (login, login),
        )
    return SessionContext(
        employee_id=int(row["employee_id"]),
        login=row["login"],
        role_code=row["role_code"],
        department_id=int(row["department_id"]),
    )


def grant_or_revoke_permission(
    conn: sqlite3.Connection,
    ctx: SessionContext,
    role_code: str,
    object_name: str,
    action_type: str,
    grant: bool = True,
) -> None:
    """Управление привилегиями ролей RBAC."""
    require_permission(conn, ctx, "role_permissions", "ADMIN")
    role = conn.execute("SELECT role_id FROM roles WHERE role_code = ?", (role_code,)).fetchone()
    perm = conn.execute(
        "SELECT permission_id FROM permissions WHERE object_name = ? AND action_type = ?",
        (object_name, action_type),
    ).fetchone()
    if not role or not perm:
        raise BusinessRuleError("Указанная роль или полномочие не найдены")

    with conn:
        if grant:
            conn.execute(
                "INSERT OR IGNORE INTO role_permissions (role_id, permission_id, granted_by) VALUES (?, ?, ?)",
                (role["role_id"], perm["permission_id"], ctx.login),
            )
        else:
            conn.execute(
                "DELETE FROM role_permissions WHERE role_id = ? AND permission_id = ?",
                (role["role_id"], perm["permission_id"]),
            )
            conn.execute(
                """
                INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
                VALUES (?, 'PRIVILEGE_REVOKED', 'role_permissions', ?, 'WARN', ?)
                """,
                (ctx.login, f"{role['role_id']}:{perm['permission_id']}",
                 f"Отозвано {action_type} на {object_name} у роли {role_code}"),
            )


def advance_lead_stage(
    conn: sqlite3.Connection,
    ctx: SessionContext,
    lead_code: str,
    new_stage: str,
    loss_reason: str | None = None,
) -> dict[str, Any]:
    """Транзакционная процедура перевода лида по воронке продаж с проверкой RLS и графа переходов."""
    require_permission(conn, ctx, "leads", "UPDATE")
    lead = conn.execute("SELECT * FROM leads WHERE lead_code = ?", (lead_code,)).fetchone()
    if not lead:
        raise BusinessRuleError(f"Лид {lead_code} не найден")

    # Имитация RLS: аккаунт-менеджер может менять только свои лиды
    if ctx.role_code == "account_mgr" and int(lead["manager_id"]) != ctx.employee_id:
        raise SecurityViolationError(f"RLS-запрет: лид {lead_code} закреплён за другим менеджером")

    old_stage = lead["stage"]
    allowed = VALID_STAGE_TRANSITIONS.get(old_stage, set())
    if new_stage not in allowed:
        raise BusinessRuleError(f"Запрещённый переход этапа воронки: {old_stage} -> {new_stage}")

    if new_stage == "lost" and (not loss_reason or len(loss_reason.strip()) < 3):
        raise BusinessRuleError("Для перевода лида в этап 'lost' обязательна причина отказа")

    with conn:
        conn.execute(
            """
            UPDATE leads
            SET stage = ?,
                first_response_at = COALESCE(first_response_at, datetime('now')),
                loss_reason = CASE WHEN ? = 'lost' THEN ? ELSE loss_reason END
            WHERE lead_id = ?
            """,
            (new_stage, new_stage, loss_reason, lead["lead_id"]),
        )
    updated = conn.execute("SELECT lead_code, stage, closed_at FROM leads WHERE lead_id = ?", (lead["lead_id"],)).fetchone()
    return dict(updated)


def search_leads_safe(
    conn: sqlite3.Connection,
    ctx: SessionContext,
    query_text: str = "",
    stage: str | None = None,
    sort_by: str = "budget",
    limit: int = 20,
) -> list[dict[str, Any]]:
    """Параметризованный поиск лидов с защитой от SQL-инъекций и учётом RLS."""
    if ctx.role_code == "analyst_ro":
        require_permission(conn, ctx, "v_rls_leads_anonymized", "SELECT")
        rows = conn.execute(
            """
            SELECT lead_code, company_masked, source_name, priority, stage, expected_budget_rub
            FROM v_rls_leads_anonymized
            WHERE (lead_code LIKE ? OR company_masked LIKE ?)
              AND (? IS NULL OR stage = ?)
            ORDER BY expected_budget_rub DESC
            LIMIT ?
            """,
            (f"%{query_text}%", f"%{query_text}%", stage, stage, max(1, min(limit, 100))),
        ).fetchall()
        return [dict(r) for r in rows]

    require_permission(conn, ctx, "leads", "SELECT")
    sort_col = ALLOWED_LEAD_SORT_COLUMNS.get(sort_by)
    if sort_col is None:
        raise BusinessRuleError(f"Недопустимое поле сортировки: {sort_by}")

    params: list[Any] = [f"%{query_text}%", f"%{query_text}%", stage, stage]
    rls_clause = ""
    if ctx.role_code == "account_mgr":
        rls_clause = " AND l.manager_id = ?"
        params.append(ctx.employee_id)
    params.append(max(1, min(limit, 100)))

    sql = (
        "SELECT l.lead_code, c.company_name, ls.source_name, e.login AS manager_login, "
        "l.priority, l.stage, l.expected_budget_rub, l.sla_deadline_at "
        "FROM leads l "
        "JOIN clients c ON c.client_id = l.client_id "
        "JOIN lead_sources ls ON ls.source_id = l.source_id "
        "JOIN employees e ON e.employee_id = l.manager_id "
        "WHERE (l.lead_code LIKE ? OR c.company_name LIKE ?) "
        "AND (? IS NULL OR l.stage = ?) "
        f"{rls_clause} "
        f"ORDER BY {sort_col} DESC, l.lead_id ASC LIMIT ?"
    )
    return [dict(r) for r in conn.execute(sql, params).fetchall()]


def create_verified_backup(
    db_path: str | Path,
    backup_dir: str | Path,
    ctx: SessionContext,
) -> dict[str, Any]:
    """Онлайн-резервное копирование через SQLite Backup API + VACUUM INTO + SHA-256 и тест восстановления."""
    src_conn = connect_db(db_path)
    try:
        require_permission(src_conn, ctx, "database", "BACKUP")
        bdir = Path(backup_dir)
        bdir.mkdir(parents=True, exist_ok=True)
        online_backup = bdir / "backup_hint_media.db"
        vacuum_copy = bdir / "vacuum_hint_media.db"
        for p in (online_backup, vacuum_copy):
            if p.exists():
                p.unlink()

        dst_conn = sqlite3.connect(str(online_backup))
        try:
            src_conn.backup(dst_conn)
        finally:
            dst_conn.close()

        src_conn.execute(f"VACUUM INTO '{str(vacuum_copy)}'")

        # Проверка целостности обеих копий и сверка числа строк
        chk_online = sqlite3.connect(str(online_backup))
        chk_vacuum = sqlite3.connect(str(vacuum_copy))
        try:
            int_online = chk_online.execute("PRAGMA integrity_check;").fetchone()[0]
            int_vacuum = chk_vacuum.execute("PRAGMA integrity_check;").fetchone()[0]
            src_leads = src_conn.execute("SELECT COUNT(*) FROM leads").fetchone()[0]
            bak_leads = chk_online.execute("SELECT COUNT(*) FROM leads").fetchone()[0]
            vac_leads = chk_vacuum.execute("SELECT COUNT(*) FROM leads").fetchone()[0]
        finally:
            chk_online.close()
            chk_vacuum.close()

        sha_online = hashlib.sha256(online_backup.read_bytes()).hexdigest()
        sha_vacuum = hashlib.sha256(vacuum_copy.read_bytes()).hexdigest()

        with src_conn:
            src_conn.execute(
                """
                INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
                VALUES (?, 'BACKUP_VERIFIED', 'database', 'hint_media.db', 'INFO', ?)
                """,
                (ctx.login, f"SHA256={sha_online[:16]}..., leads={bak_leads}/{src_leads}"),
            )

        return {
            "online_backup": online_backup.name,
            "online_size_bytes": online_backup.stat().st_size,
            "online_sha256": sha_online,
            "online_integrity": int_online,
            "vacuum_copy": vacuum_copy.name,
            "vacuum_size_bytes": vacuum_copy.stat().st_size,
            "vacuum_sha256": sha_vacuum,
            "vacuum_integrity": int_vacuum,
            "leads_match": (src_leads == bak_leads == vac_leads),
            "leads_count": src_leads,
        }
    finally:
        src_conn.close()
