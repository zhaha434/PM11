-- 07_security_backup.sql
-- Проверки целостности, ролевой матрицы RBAC, сетевых ACL и журнала аудита

PRAGMA integrity_check;
PRAGMA foreign_key_check;

-- Матрица ролевых привилегий по ролям
SELECT
    r.role_code,
    r.role_title,
    COUNT(rp.permission_id) AS granted_permissions
FROM roles r
LEFT JOIN role_permissions rp ON rp.role_id = r.role_id
GROUP BY r.role_id, r.role_code, r.role_title
ORDER BY granted_permissions DESC;

-- Доступ ролей к сетевым ресурсам
SELECT
    r.role_code,
    nr.resource_code,
    nr.unc_or_uri,
    acl.access_level
FROM resource_acl acl
JOIN roles r ON r.role_id = acl.role_id
JOIN network_resources nr ON nr.resource_id = acl.resource_id
WHERE acl.access_level <> 'denied'
ORDER BY r.role_code, nr.resource_code;

-- Последние 10 записей журнала аудита
SELECT
    audit_id,
    event_time,
    actor_login,
    action_code,
    target_table,
    severity,
    details
FROM audit_log
ORDER BY audit_id DESC
LIMIT 10;
