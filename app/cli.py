"""
CLI-утилита демонстрации работы, аналитики, защиты и резервного копирования БД
ООО «Хинт Медиа».
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BASE_DIR / "app"))

import hint_db_admin as hdb  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="Администрирование БД ООО «Хинт Медиа»")
    parser.add_argument("--db", default=str(BASE_DIR / "hint_media.db"))
    parser.add_argument("--sql-dir", default=str(BASE_DIR / "sql"))
    parser.add_argument("--backup-dir", default=str(BASE_DIR / "backups"))
    parser.add_argument("--facts-out", default=str(BASE_DIR / "output" / "facts.json"))
    args = parser.parse_args()

    init_info = hdb.init_database(args.db, args.sql_dir)
    conn = hdb.connect_db(args.db)
    admin_ctx = hdb.SessionContext(employee_id=1, login="j.bekmirzaev", role_code="admin_db", department_id=5)

    # Аналитика воронки и SLA
    funnel = [dict(r) for r in conn.execute("SELECT * FROM v_lead_funnel_summary ORDER BY leads_count DESC").fetchall()]
    sla_summary = [
        dict(r)
        for r in conn.execute(
            """
            SELECT priority,
                   COUNT(*) AS total,
                   SUM(CASE WHEN sla_status='MET' THEN 1 ELSE 0 END) AS met,
                   SUM(CASE WHEN sla_status IN ('BREACHED','OVERDUE_OPEN') THEN 1 ELSE 0 END) AS violated,
                   ROUND(AVG(actual_response_min), 1) AS avg_min
            FROM v_sla_compliance_report
            GROUP BY priority
            ORDER BY avg_min ASC
            """
        ).fetchall()
    ]
    managers = [dict(r) for r in conn.execute("SELECT * FROM v_manager_kpi WHERE total_leads > 0 ORDER BY won_budget_rub DESC").fetchall()]

    # Проверка EXPLAIN QUERY PLAN и времени выборки
    t0 = time.perf_counter()
    eqp_rows = [
        dict(r)
        for r in conn.execute(
            "EXPLAIN QUERY PLAN SELECT lead_id, lead_code, expected_budget_rub "
            "FROM leads WHERE stage='proposal' AND manager_id=4 ORDER BY expected_budget_rub DESC"
        ).fetchall()
    ]
    t_idx = (time.perf_counter() - t0) * 1000.0

    # Проверка регистрации пользователя и очереди почты
    new_uid = hdb.register_employee(
        conn, admin_ctx, "k.smirnov", "Смирнов Кирилл Павлович",
        "k.smirnov@hintmedia.ru", "SALES", "account_mgr", "HintMedia#2026!"
    )
    # Проверка защиты от SQL-инъекции
    sqli_probe = hdb.search_leads_safe(conn, admin_ctx, query_text="' OR '1'='1", sort_by="budget")

    # Резервная копия
    backup_info = hdb.create_verified_backup(args.db, args.backup_dir, admin_ctx)

    mail_count = conn.execute("SELECT COUNT(*) FROM mail_queue").fetchone()[0]
    audit_count = conn.execute("SELECT COUNT(*) FROM audit_log").fetchone()[0]
    briefs_count = conn.execute("SELECT COUNT(*) FROM client_briefs").fetchone()[0]
    clients_count = conn.execute("SELECT COUNT(*) FROM clients").fetchone()[0]
    employees_count = conn.execute("SELECT COUNT(*) FROM employees").fetchone()[0]
    conn.close()

    facts = {
        "init": init_info,
        "counts": {
            "employees": employees_count,
            "clients": clients_count,
            "leads": backup_info["leads_count"],
            "client_briefs": briefs_count,
            "mail_queue": mail_count,
            "audit_log": audit_count,
            "new_employee_id": new_uid,
            "sqli_probe_returned": len(sqli_probe),
        },
        "funnel": funnel,
        "sla_summary": sla_summary,
        "managers": managers,
        "explain_query_plan": eqp_rows,
        "eqp_time_ms": round(t_idx, 3),
        "backup": backup_info,
    }

    out_path = Path(args.facts_out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(facts, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(facts, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
