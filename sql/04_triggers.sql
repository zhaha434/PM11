-- 04_triggers.sql
-- Триггеры целостности, SLA-расчёта, истории воронки, почтовых уведомлений и защиты аудита

-- 1. Автоматический расчёт SLA-дедлайна при создании лида + запись в историю и почтовую очередь
CREATE TRIGGER IF NOT EXISTS trg_leads_after_insert
AFTER INSERT ON leads
BEGIN
    UPDATE leads
    SET sla_deadline_at = datetime(
        NEW.created_at,
        '+' || (SELECT response_min FROM sla_policies WHERE priority = NEW.priority) || ' minutes'
    )
    WHERE lead_id = NEW.lead_id;

    INSERT INTO lead_stage_history (lead_id, old_stage, new_stage, changed_by, changed_at, comment)
    VALUES (NEW.lead_id, NULL, NEW.stage, 'trg_leads_after_insert', NEW.created_at,
            'Первичная регистрация лида с приоритетом ' || NEW.priority);

    INSERT INTO mail_queue (server_id, recipient_email, subject, body_text, queue_status)
    SELECT
        (SELECT server_id FROM mail_servers WHERE status = 'active' ORDER BY server_id LIMIT 1),
        e.email,
        'Новый лид ' || NEW.lead_code || ' [' || upper(NEW.priority) || ']',
        'Назначен лид ' || NEW.lead_code || ', плановый бюджет: ' || printf('%.2f', NEW.expected_budget_rub) || ' руб.',
        'queued'
    FROM employees e
    WHERE e.employee_id = NEW.manager_id
      AND EXISTS (SELECT 1 FROM mail_servers WHERE status = 'active');

    INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
    VALUES ('system_trigger', 'LEAD_INSERT', 'leads', CAST(NEW.lead_id AS TEXT), 'INFO',
            'Создан лид ' || NEW.lead_code || ', этап=' || NEW.stage);
END;

-- 2. Отслеживание смены этапа воронки и автоматическая фиксация закрытия (won/lost)
CREATE TRIGGER IF NOT EXISTS trg_leads_stage_change
AFTER UPDATE OF stage ON leads
WHEN OLD.stage <> NEW.stage
BEGIN
    INSERT INTO lead_stage_history (lead_id, old_stage, new_stage, changed_by, comment)
    VALUES (NEW.lead_id, OLD.stage, NEW.stage, 'trg_leads_stage_change',
            'Переход этапа воронки: ' || OLD.stage || ' -> ' || NEW.stage);

    UPDATE leads
    SET closed_at = CASE
        WHEN NEW.stage IN ('won', 'lost') THEN COALESCE(NEW.closed_at, datetime('now'))
        ELSE NULL
    END
    WHERE lead_id = NEW.lead_id;

    INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
    VALUES ('system_trigger', 'LEAD_STAGE_CHANGE', 'leads', CAST(NEW.lead_id AS TEXT), 'INFO',
            'Лид ' || NEW.lead_code || ': ' || OLD.stage || ' -> ' || NEW.stage);
END;

-- 3. Запрет утверждения брифа с бюджетом выше 150% от оценки лида без пересмотра, плюс аудит
CREATE TRIGGER IF NOT EXISTS trg_briefs_validate_update
BEFORE UPDATE OF approval_status, approved_budget ON client_briefs
BEGIN
    SELECT CASE
        WHEN NEW.approval_status = 'approved'
             AND NEW.approved_budget > (SELECT expected_budget_rub * 1.5 FROM leads WHERE lead_id = NEW.lead_id)
        THEN RAISE(ABORT, 'ERR_BRIEF_BUDGET: Утверждённый бюджет брифа превышает 150% оценки лида')
    END;
END;

-- 4. Автоматическое обновление timestamp брифа и запись в аудит при утверждении
CREATE TRIGGER IF NOT EXISTS trg_briefs_after_approve
AFTER UPDATE OF approval_status ON client_briefs
WHEN OLD.approval_status <> NEW.approval_status AND NEW.approval_status = 'approved'
BEGIN
    UPDATE client_briefs SET updated_at = datetime('now') WHERE brief_id = NEW.brief_id;
    INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
    VALUES ('system_trigger', 'BRIEF_APPROVED', 'client_briefs', CAST(NEW.brief_id AS TEXT), 'INFO',
            'Утверждён бриф "' || NEW.brief_title || '" на сумму ' || printf('%.2f', NEW.approved_budget));
END;

-- 5. Аудит блокировки учётной записи или смены роли сотрудника
CREATE TRIGGER IF NOT EXISTS trg_employees_security_audit
AFTER UPDATE OF is_locked, role_id ON employees
BEGIN
    INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
    VALUES (
        'sec_monitor',
        CASE
            WHEN NEW.is_locked = 1 AND OLD.is_locked = 0 THEN 'ACCOUNT_LOCKED'
            WHEN NEW.role_id <> OLD.role_id THEN 'ROLE_CHANGED'
            ELSE 'ACCOUNT_SECURITY_UPDATE'
        END,
        'employees',
        NEW.login,
        CASE WHEN NEW.is_locked = 1 AND OLD.is_locked = 0 THEN 'ALERT' ELSE 'WARN' END,
        'Логин=' || NEW.login || ', locked=' || OLD.is_locked || '->' || NEW.is_locked ||
        ', role_id=' || OLD.role_id || '->' || NEW.role_id
    );
END;

-- 6. Аудит выдачи и отзыва полномочий ролям
CREATE TRIGGER IF NOT EXISTS trg_role_perm_insert
AFTER INSERT ON role_permissions
BEGIN
    INSERT INTO audit_log (actor_login, action_code, target_table, target_pk, severity, details)
    VALUES (NEW.granted_by, 'PRIVILEGE_GRANTED', 'role_permissions',
            NEW.role_id || ':' || NEW.permission_id, 'WARN',
            'Назначено разрешение permission_id=' || NEW.permission_id || ' роли role_id=' || NEW.role_id);
END;

-- 7. Защита неизменяемости журнала аудита (запрет DELETE и UPDATE)
CREATE TRIGGER IF NOT EXISTS trg_audit_prevent_delete
BEFORE DELETE ON audit_log
BEGIN
    SELECT RAISE(ABORT, 'SEC_AUDIT_IMMUTABLE: Удаление записей журнала аудита строго запрещено');
END;

CREATE TRIGGER IF NOT EXISTS trg_audit_prevent_update
BEFORE UPDATE ON audit_log
BEGIN
    SELECT RAISE(ABORT, 'SEC_AUDIT_IMMUTABLE: Изменение записей журнала аудита строго запрещено');
END;
