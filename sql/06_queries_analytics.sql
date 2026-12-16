-- 06_queries_analytics.sql
-- Аналитические запросы, CTE, оконные функции и планы выполнения EXPLAIN QUERY PLAN

-- Q1. Воронка продаж с накопительным процентом и бюджетом
SELECT
    stage_code,
    leads_count,
    printf('%.2f', total_budget_rub) AS total_budget_rub,
    printf('%.2f', avg_budget_rub) AS avg_budget_rub,
    share_pct || '%' AS share_of_funnel
FROM v_lead_funnel_summary
ORDER BY leads_count DESC;

-- Q2. Эффективность рекламных каналов (CTE + оконная функция RANK)
WITH channel_stats AS (
    SELECT
        ls.source_name,
        ls.channel_group,
        COUNT(l.lead_id) AS total_leads,
        SUM(CASE WHEN l.stage = 'won' THEN 1 ELSE 0 END) AS won_count,
        ROUND(SUM(l.expected_budget_rub), 2) AS pipeline_rub,
        ROUND(SUM(CASE WHEN l.stage = 'won' THEN l.expected_budget_rub ELSE 0 END), 2) AS won_rub
    FROM lead_sources ls
    LEFT JOIN leads l ON l.source_id = ls.source_id
    GROUP BY ls.source_id, ls.source_name, ls.channel_group
)
SELECT
    RANK() OVER (ORDER BY won_rub DESC, total_leads DESC) AS channel_rank,
    source_name,
    channel_group,
    total_leads,
    won_count,
    ROUND(100.0 * won_count / NULLIF(total_leads, 0), 1) AS win_conv_pct,
    pipeline_rub,
    won_rub
FROM channel_stats
ORDER BY channel_rank;

-- Q3. Сводка соблюдения SLA по приоритетам
SELECT
    priority,
    COUNT(*) AS total_leads,
    SUM(CASE WHEN sla_status = 'MET' THEN 1 ELSE 0 END) AS sla_met,
    SUM(CASE WHEN sla_status IN ('BREACHED', 'OVERDUE_OPEN') THEN 1 ELSE 0 END) AS sla_violated,
    ROUND(AVG(actual_response_min), 1) AS avg_response_min,
    MAX(sla_limit_min) AS limit_min
FROM v_sla_compliance_report
GROUP BY priority
ORDER BY limit_min ASC;

-- Q4. KPI менеджеров с ранжированием по выигранному бюджету
SELECT
    full_name,
    dept_name,
    total_leads,
    won_leads,
    win_rate_pct,
    won_budget_rub
FROM v_manager_kpi
WHERE total_leads > 0
ORDER BY won_budget_rub DESC;

-- Q5. Проверка плана выполнения (использование композитного индекса idx_leads_stage_manager)
EXPLAIN QUERY PLAN
SELECT lead_id, lead_code, expected_budget_rub
FROM leads
WHERE stage = 'proposal' AND manager_id = 4
ORDER BY expected_budget_rub DESC;

-- Q6. Проверка плана выполнения по индексу SLA-дедлайнов
EXPLAIN QUERY PLAN
SELECT lead_id, lead_code, sla_deadline_at
FROM leads
WHERE sla_deadline_at < '2026-06-28 00:00:00' AND first_response_at IS NULL;
