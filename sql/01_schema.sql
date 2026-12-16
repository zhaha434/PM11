-- 01_schema.sql
-- База данных учёта лидов, клиентских брифов, воронки продаж и SLA-контроля заявок
-- ООО «Хинт Медиа» (SQLite 3)

PRAGMA foreign_keys = ON;

-- 1. Отделы агентства
CREATE TABLE IF NOT EXISTS departments (
    department_id   INTEGER PRIMARY KEY AUTOINCREMENT,
    dept_code       TEXT NOT NULL UNIQUE CHECK (length(dept_code) BETWEEN 2 AND 16),
    dept_name       TEXT NOT NULL UNIQUE,
    head_email      TEXT NOT NULL CHECK (head_email LIKE '%@hintmedia.ru')
);

-- 2. Роли RBAC
CREATE TABLE IF NOT EXISTS roles (
    role_id         INTEGER PRIMARY KEY AUTOINCREMENT,
    role_code       TEXT NOT NULL UNIQUE CHECK (role_code IN (
                        'admin_db', 'sales_head', 'account_mgr',
                        'analyst_ro', 'sec_auditor', 'mail_operator'
                    )),
    role_title      TEXT NOT NULL,
    description     TEXT NOT NULL,
    max_sessions    INTEGER NOT NULL DEFAULT 3 CHECK (max_sessions BETWEEN 1 AND 20)
);

-- 3. Каталог полномочий (объектов доступа)
CREATE TABLE IF NOT EXISTS permissions (
    permission_id   INTEGER PRIMARY KEY AUTOINCREMENT,
    object_name     TEXT NOT NULL,
    action_type     TEXT NOT NULL CHECK (action_type IN ('SELECT', 'INSERT', 'UPDATE', 'DELETE', 'ADMIN', 'BACKUP')),
    description     TEXT NOT NULL,
    UNIQUE (object_name, action_type)
);

-- 4. Матрица ролевых привилегий (M:N)
CREATE TABLE IF NOT EXISTS role_permissions (
    role_id         INTEGER NOT NULL REFERENCES roles(role_id) ON UPDATE CASCADE ON DELETE CASCADE,
    permission_id   INTEGER NOT NULL REFERENCES permissions(permission_id) ON UPDATE CASCADE ON DELETE CASCADE,
    granted_at      TEXT NOT NULL DEFAULT (datetime('now')),
    granted_by      TEXT NOT NULL DEFAULT 'system_init',
    PRIMARY KEY (role_id, permission_id)
);

-- 5. Сетевые ресурсы и сервисы локальной сети ООО «Хинт Медиа»
CREATE TABLE IF NOT EXISTS network_resources (
    resource_id     INTEGER PRIMARY KEY AUTOINCREMENT,
    resource_code   TEXT NOT NULL UNIQUE,
    resource_type   TEXT NOT NULL CHECK (resource_type IN ('smb_share', 'db_endpoint', 'mail_relay', 'analytics_bi')),
    unc_or_uri      TEXT NOT NULL UNIQUE,
    vlan_segment    TEXT NOT NULL,
    is_encrypted    INTEGER NOT NULL DEFAULT 1 CHECK (is_encrypted IN (0, 1))
);

-- 6. Права доступа ролей к сетевым ресурсам (ACL)
CREATE TABLE IF NOT EXISTS resource_acl (
    role_id         INTEGER NOT NULL REFERENCES roles(role_id) ON UPDATE CASCADE ON DELETE CASCADE,
    resource_id     INTEGER NOT NULL REFERENCES network_resources(resource_id) ON UPDATE CASCADE ON DELETE CASCADE,
    access_level    TEXT NOT NULL CHECK (access_level IN ('denied', 'read_only', 'read_write', 'admin')),
    updated_at      TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (role_id, resource_id)
);

-- 7. Учётные записи сотрудников локальной сети и БД
CREATE TABLE IF NOT EXISTS employees (
    employee_id     INTEGER PRIMARY KEY AUTOINCREMENT,
    login           TEXT NOT NULL UNIQUE CHECK (length(login) BETWEEN 3 AND 32 AND login NOT GLOB '*[^a-z0-9._-]*'),
    full_name       TEXT NOT NULL CHECK (length(trim(full_name)) >= 5),
    email           TEXT NOT NULL UNIQUE CHECK (email LIKE '%@hintmedia.ru'),
    department_id   INTEGER NOT NULL REFERENCES departments(department_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    role_id         INTEGER NOT NULL REFERENCES roles(role_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    password_hash   TEXT NOT NULL CHECK (length(password_hash) = 64),
    password_salt   TEXT NOT NULL CHECK (length(password_salt) = 32),
    failed_attempts INTEGER NOT NULL DEFAULT 0 CHECK (failed_attempts >= 0),
    is_locked       INTEGER NOT NULL DEFAULT 0 CHECK (is_locked IN (0, 1)),
    is_active       INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
    expires_at      TEXT NOT NULL,
    created_at      TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 8. Регистрация почтовых серверов агентства
CREATE TABLE IF NOT EXISTS mail_servers (
    server_id       INTEGER PRIMARY KEY AUTOINCREMENT,
    server_code     TEXT NOT NULL UNIQUE,
    smtp_host       TEXT NOT NULL UNIQUE,
    smtp_port       INTEGER NOT NULL CHECK (smtp_port IN (25, 465, 587, 2525)),
    use_tls         INTEGER NOT NULL DEFAULT 1 CHECK (use_tls IN (0, 1)),
    sender_domain   TEXT NOT NULL,
    status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'standby', 'disabled')),
    registered_by   INTEGER REFERENCES employees(employee_id) ON UPDATE CASCADE ON DELETE SET NULL,
    registered_at   TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 9. Источники лидов (рекламные каналы)
CREATE TABLE IF NOT EXISTS lead_sources (
    source_id       INTEGER PRIMARY KEY AUTOINCREMENT,
    source_code     TEXT NOT NULL UNIQUE,
    source_name     TEXT NOT NULL UNIQUE,
    channel_group   TEXT NOT NULL CHECK (channel_group IN ('paid_search', 'social_ads', 'organic', 'referral', 'outbound')),
    avg_cpl_rub     REAL NOT NULL DEFAULT 0.0 CHECK (avg_cpl_rub >= 0.0)
);

-- 10. Политики SLA обработки заявок
CREATE TABLE IF NOT EXISTS sla_policies (
    sla_id          INTEGER PRIMARY KEY AUTOINCREMENT,
    priority        TEXT NOT NULL UNIQUE CHECK (priority IN ('critical', 'high', 'normal', 'low')),
    response_min    INTEGER NOT NULL CHECK (response_min > 0),
    escalation_min  INTEGER NOT NULL CHECK (escalation_min > response_min),
    notify_head     INTEGER NOT NULL DEFAULT 1 CHECK (notify_head IN (0, 1))
);

-- 11. Клиенты (компании-заказчики)
CREATE TABLE IF NOT EXISTS clients (
    client_id       INTEGER PRIMARY KEY AUTOINCREMENT,
    company_name    TEXT NOT NULL CHECK (length(trim(company_name)) >= 2),
    inn             TEXT NOT NULL UNIQUE CHECK (length(inn) IN (10, 12) AND inn NOT GLOB '*[^0-9]*'),
    industry        TEXT NOT NULL,
    contact_person  TEXT NOT NULL,
    contact_phone   TEXT NOT NULL,
    contact_email   TEXT NOT NULL CHECK (contact_email LIKE '%@%.%'),
    created_at      TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 12. Входящие лиды и воронка продаж
CREATE TABLE IF NOT EXISTS leads (
    lead_id             INTEGER PRIMARY KEY AUTOINCREMENT,
    lead_code           TEXT NOT NULL UNIQUE,
    client_id           INTEGER NOT NULL REFERENCES clients(client_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    source_id           INTEGER NOT NULL REFERENCES lead_sources(source_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    manager_id          INTEGER NOT NULL REFERENCES employees(employee_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    priority            TEXT NOT NULL DEFAULT 'normal' REFERENCES sla_policies(priority) ON UPDATE CASCADE ON DELETE RESTRICT,
    stage               TEXT NOT NULL DEFAULT 'new' CHECK (stage IN ('new', 'qualified', 'briefing', 'proposal', 'won', 'lost')),
    expected_budget_rub REAL NOT NULL CHECK (expected_budget_rub >= 0.0),
    created_at          TEXT NOT NULL DEFAULT (datetime('now')),
    sla_deadline_at     TEXT,
    first_response_at   TEXT,
    closed_at           TEXT,
    loss_reason         TEXT,
    CHECK (stage <> 'lost' OR (loss_reason IS NOT NULL AND length(trim(loss_reason)) >= 3))
);

-- 13. Клиентские брифы по лидам
CREATE TABLE IF NOT EXISTS client_briefs (
    brief_id        INTEGER PRIMARY KEY AUTOINCREMENT,
    lead_id         INTEGER NOT NULL UNIQUE REFERENCES leads(lead_id) ON UPDATE CASCADE ON DELETE CASCADE,
    brief_title     TEXT NOT NULL,
    target_kpi      TEXT NOT NULL,
    target_channels TEXT NOT NULL,
    approved_budget REAL NOT NULL CHECK (approved_budget > 0.0),
    resource_id     INTEGER NOT NULL REFERENCES network_resources(resource_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    file_rel_path   TEXT NOT NULL,
    approval_status TEXT NOT NULL DEFAULT 'draft' CHECK (approval_status IN ('draft', 'review', 'approved', 'rejected')),
    updated_at      TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 14. История переходов лидов по этапам воронки
CREATE TABLE IF NOT EXISTS lead_stage_history (
    history_id      INTEGER PRIMARY KEY AUTOINCREMENT,
    lead_id         INTEGER NOT NULL REFERENCES leads(lead_id) ON UPDATE CASCADE ON DELETE CASCADE,
    old_stage       TEXT,
    new_stage       TEXT NOT NULL CHECK (new_stage IN ('new', 'qualified', 'briefing', 'proposal', 'won', 'lost')),
    changed_by      TEXT NOT NULL DEFAULT 'system',
    changed_at      TEXT NOT NULL DEFAULT (datetime('now')),
    comment         TEXT
);

-- 15. Локальная очередь почтовых уведомлений (имитация SMTP-отправки)
CREATE TABLE IF NOT EXISTS mail_queue (
    mail_id         INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id       INTEGER NOT NULL REFERENCES mail_servers(server_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    recipient_email TEXT NOT NULL CHECK (recipient_email LIKE '%@%.%'),
    subject         TEXT NOT NULL,
    body_text       TEXT NOT NULL,
    queue_status    TEXT NOT NULL DEFAULT 'queued' CHECK (queue_status IN ('queued', 'simulated_sent', 'failed')),
    created_at      TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 16. Неизменяемый журнал аудита действий и безопасности
CREATE TABLE IF NOT EXISTS audit_log (
    audit_id        INTEGER PRIMARY KEY AUTOINCREMENT,
    event_time      TEXT NOT NULL DEFAULT (datetime('now')),
    actor_login     TEXT NOT NULL,
    action_code     TEXT NOT NULL,
    target_table    TEXT NOT NULL,
    target_pk       TEXT NOT NULL,
    severity        TEXT NOT NULL DEFAULT 'INFO' CHECK (severity IN ('INFO', 'WARN', 'ALERT')),
    details         TEXT NOT NULL
);
