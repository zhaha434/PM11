-- 03_views.sql
-- Отчётные и защитные представления (VIEW) базы данных ООО «Хинт Медиа»

-- 1. Сводка воронки продаж по этапам
CREATE VIEW IF NOT EXISTS v_lead_funnel_summary AS
SELECT
    l.stage AS stage_code,
    COUNT(*) AS leads_count,
    ROUND(SUM(l.expected_budget_rub), 2) AS total_budget_rub,
    ROUND(AVG(l.expected_budget_rub), 2) AS avg_budget_rub,
    ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM leads), 2) AS share_pct
FROM leads l
GROUP BY l.stage;

-- 2. Отчёт по соблюдению SLA на первый ответ
CREATE VIEW IF NOT EXISTS v_sla_compliance_report AS
SELECT
    l.lead_id,
    l.lead_code,
    c.company_name,
    e.full_name AS manager_name,
    l.priority,
    sp.response_min AS sla_limit_min,
    l.created_at,
    l.sla_deadline_at,
    l.first_response_at,
    ROUND((julianday(COALESCE(l.first_response_at, '2026-07-01 12:00:00')) - julianday(l.created_at)) * 1440.0, 1) AS actual_response_min,
    CASE
        WHEN l.first_response_at IS NULL AND datetime('2026-07-01 12:00:00') > datetime(l.sla_deadline_at) THEN 'OVERDUE_OPEN'
        WHEN l.first_response_at IS NULL THEN 'IN_SLA_OPEN'
        WHEN datetime(l.first_response_at) <= datetime(l.sla_deadline_at) THEN 'MET'
        ELSE 'BREACHED'
    END AS sla_status
FROM leads l
JOIN clients c ON c.client_id = l.client_id
JOIN employees e ON e.employee_id = l.manager_id
JOIN sla_policies sp ON sp.priority = l.priority;

-- 3. KPI менеджеров по лидам и конверсии в победу (won)
CREATE VIEW IF NOT EXISTS v_manager_kpi AS
SELECT
    e.employee_id,
    e.login,
    e.full_name,
    d.dept_name,
    COUNT(l.lead_id) AS total_leads,
    SUM(CASE WHEN l.stage = 'won' THEN 1 ELSE 0 END) AS won_leads,
    SUM(CASE WHEN l.stage = 'lost' THEN 1 ELSE 0 END) AS lost_leads,
    ROUND(100.0 * SUM(CASE WHEN l.stage = 'won' THEN 1 ELSE 0 END) / NULLIF(COUNT(l.lead_id), 0), 2) AS win_rate_pct,
    ROUND(COALESCE(SUM(CASE WHEN l.stage = 'won' THEN l.expected_budget_rub ELSE 0 END), 0), 2) AS won_budget_rub
FROM employees e
JOIN departments d ON d.department_id = e.department_id
LEFT JOIN leads l ON l.manager_id = e.employee_id
GROUP BY e.employee_id, e.login, e.full_name, d.dept_name;

-- 4. Эффективная матрица RBAC и сетевых ACL
CREATE VIEW IF NOT EXISTS v_rbac_matrix_effective AS
SELECT
    r.role_code,
    r.role_title,
    p.object_name,
    p.action_type,
    rp.granted_by,
    rp.granted_at
FROM roles r
JOIN role_permissions rp ON rp.role_id = r.role_id
JOIN permissions p ON p.permission_id = rp.permission_id
ORDER BY r.role_code, p.object_name, p.action_type;

-- 5. Маскированное представление лидов (обезличенные контакты для роли analyst_ro)
CREATE VIEW IF NOT EXISTS v_rls_leads_anonymized AS
SELECT
    l.lead_id,
    l.lead_code,
    c.industry,
    substr(c.company_name, 1, 3) || '***' AS company_masked,
    ls.source_name,
    l.priority,
    l.stage,
    l.expected_budget_rub,
    l.created_at,
    l.sla_deadline_at,
    l.first_response_at
FROM leads l
JOIN clients c ON c.client_id = l.client_id
JOIN lead_sources ls ON ls.source_id = l.source_id;

-- 6. Оперативные оповещения безопасности
CREATE VIEW IF NOT EXISTS v_security_audit_alerts AS
SELECT
    audit_id,
    event_time,
    actor_login,
    action_code,
    target_table,
    severity,
    details
FROM audit_log
WHERE severity IN ('WARN', 'ALERT')
ORDER BY audit_id DESC;
