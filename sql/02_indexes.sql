-- 02_indexes.sql
-- Индексы для ускорения аналитических запросов, SLA-мониторинга и аудита

CREATE INDEX IF NOT EXISTS idx_leads_stage_manager
    ON leads(stage, manager_id, expected_budget_rub DESC);

CREATE INDEX IF NOT EXISTS idx_leads_sla_deadline
    ON leads(sla_deadline_at, first_response_at);

CREATE INDEX IF NOT EXISTS idx_leads_source_created
    ON leads(source_id, created_at);

CREATE INDEX IF NOT EXISTS idx_briefs_status_budget
    ON client_briefs(approval_status, approved_budget DESC);

CREATE INDEX IF NOT EXISTS idx_history_lead_time
    ON lead_stage_history(lead_id, changed_at);

CREATE INDEX IF NOT EXISTS idx_mail_queue_status_time
    ON mail_queue(queue_status, created_at);

CREATE INDEX IF NOT EXISTS idx_audit_time_severity
    ON audit_log(event_time DESC, severity);

CREATE INDEX IF NOT EXISTS idx_audit_actor_table
    ON audit_log(actor_login, target_table);

CREATE INDEX IF NOT EXISTS idx_employees_role_active
    ON employees(role_id, is_active, is_locked);

CREATE INDEX IF NOT EXISTS idx_clients_industry
    ON clients(industry, company_name);
