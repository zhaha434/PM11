-- 05_seed_data.sql
-- Демонстрационные данные ООО «Хинт Медиа»

PRAGMA foreign_keys = ON;

INSERT INTO departments (dept_code, dept_name, head_email) VALUES
    ('SALES', 'Отдел продаж и аккаунтинга', 'sales.head@hintmedia.ru'),
    ('PERF',  'Отдел performance-маркетинга', 'perf.head@hintmedia.ru'),
    ('SMM',   'Отдел SMM и контент-продюсирования', 'smm.head@hintmedia.ru'),
    ('SEO',   'Отдел поисковой оптимизации', 'seo.head@hintmedia.ru'),
    ('DATA',  'Отдел аналитики и баз данных', 'data.head@hintmedia.ru'),
    ('SEC',   'Служба информационной безопасности', 'sec.head@hintmedia.ru');

INSERT INTO roles (role_code, role_title, description, max_sessions) VALUES
    ('admin_db',      'Администратор БД',           'Полные права DDL/DML, управление ролями и резервное копирование', 2),
    ('sales_head',    'Руководитель отдела продаж', 'Управление всеми лидами, брифами, SLA-эскалацией и отчётами', 5),
    ('account_mgr',   'Аккаунт-менеджер',           'Работа с закреплёнными лидами, брифами и воронкой продаж', 5),
    ('analyst_ro',    'Бизнес-аналитик (RO)',       'Чтение обезличенной аналитики и представлений без ПДн', 4),
    ('sec_auditor',   'Аудитор безопасности',       'Контроль audit_log, матрицы прав и сетевых ACL без прав DML на бизнес-таблицы', 2),
    ('mail_operator', 'Оператор почтового шлюза',   'Сопровождение mail_servers и очереди уведомлений mail_queue', 2);

INSERT INTO permissions (object_name, action_type, description) VALUES
    ('leads', 'SELECT', 'Чтение карточек лидов'),
    ('leads', 'INSERT', 'Регистрация новых лидов'),
    ('leads', 'UPDATE', 'Смена этапов воронки и обновление SLA'),
    ('leads', 'DELETE', 'Удаление ошибочных лидов'),
    ('client_briefs', 'SELECT', 'Чтение клиентских брифов'),
    ('client_briefs', 'INSERT', 'Создание клиентских брифов'),
    ('client_briefs', 'UPDATE', 'Редактирование и согласование брифов'),
    ('clients', 'SELECT', 'Чтение реквизитов клиентов'),
    ('clients', 'INSERT', 'Регистрация новых клиентов'),
    ('employees', 'SELECT', 'Просмотр реестра сотрудников'),
    ('employees', 'ADMIN', 'Регистрация, блокировка и смена ролей пользователей'),
    ('role_permissions', 'ADMIN', 'Распределение и отзыв привилегий ролей'),
    ('mail_servers', 'ADMIN', 'Регистрация и настройка почтовых серверов'),
    ('mail_queue', 'SELECT', 'Просмотр очереди уведомлений'),
    ('mail_queue', 'UPDATE', 'Обработка статусов почтовой очереди'),
    ('audit_log', 'SELECT', 'Чтение неизменяемого журнала аудита'),
    ('v_rls_leads_anonymized', 'SELECT', 'Чтение обезличенной аналитики лидов'),
    ('database', 'BACKUP', 'Выполнение резервного копирования и проверки целостности');

-- Матрица привилегий RBAC
INSERT INTO role_permissions (role_id, permission_id, granted_by)
SELECT r.role_id, p.permission_id, 'init_admin'
FROM roles r, permissions p
WHERE r.role_code = 'admin_db';

INSERT INTO role_permissions (role_id, permission_id, granted_by)
SELECT r.role_id, p.permission_id, 'init_admin'
FROM roles r JOIN permissions p
WHERE r.role_code = 'sales_head'
  AND (
    (p.object_name IN ('leads', 'client_briefs', 'clients') AND p.action_type IN ('SELECT', 'INSERT', 'UPDATE'))
    OR (p.object_name = 'leads' AND p.action_type = 'DELETE')
    OR (p.object_name IN ('employees', 'mail_queue', 'v_rls_leads_anonymized') AND p.action_type = 'SELECT')
  );

INSERT INTO role_permissions (role_id, permission_id, granted_by)
SELECT r.role_id, p.permission_id, 'init_admin'
FROM roles r JOIN permissions p
WHERE r.role_code = 'account_mgr'
  AND (
    (p.object_name IN ('leads', 'client_briefs') AND p.action_type IN ('SELECT', 'INSERT', 'UPDATE'))
    OR (p.object_name IN ('clients', 'v_rls_leads_anonymized') AND p.action_type = 'SELECT')
    OR (p.object_name = 'clients' AND p.action_type = 'INSERT')
  );

INSERT INTO role_permissions (role_id, permission_id, granted_by)
SELECT r.role_id, p.permission_id, 'init_admin'
FROM roles r JOIN permissions p
WHERE r.role_code = 'analyst_ro'
  AND p.object_name IN ('v_rls_leads_anonymized', 'mail_queue')
  AND p.action_type = 'SELECT';

INSERT INTO role_permissions (role_id, permission_id, granted_by)
SELECT r.role_id, p.permission_id, 'init_admin'
FROM roles r JOIN permissions p
WHERE r.role_code = 'sec_auditor'
  AND (
    (p.object_name IN ('audit_log', 'employees', 'v_rls_leads_anonymized') AND p.action_type = 'SELECT')
    OR (p.object_name = 'database' AND p.action_type = 'BACKUP')
  );

INSERT INTO role_permissions (role_id, permission_id, granted_by)
SELECT r.role_id, p.permission_id, 'init_admin'
FROM roles r JOIN permissions p
WHERE r.role_code = 'mail_operator'
  AND (
    (p.object_name = 'mail_servers' AND p.action_type = 'ADMIN')
    OR (p.object_name = 'mail_queue' AND p.action_type IN ('SELECT', 'UPDATE'))
  );

-- Сетевые ресурсы
INSERT INTO network_resources (resource_code, resource_type, unc_or_uri, vlan_segment, is_encrypted) VALUES
    ('FS_BRIEFS',    'smb_share',    '\\fs-hint.local\briefs$',       'VLAN-20-CORP', 1),
    ('FS_EXPORTS',   'smb_share',    '\\fs-hint.local\crm_exports$',  'VLAN-20-CORP', 1),
    ('DB_CORE',      'db_endpoint',  'sqlite://db-crm.hintmedia.local/hint_leads.db', 'VLAN-10-DB', 1),
    ('SMTP_PRIMARY', 'mail_relay',   'smtps://smtp.hintmedia.local:465', 'VLAN-30-MAIL', 1),
    ('BI_PORTAL',    'analytics_bi', 'https://bi.hintmedia.local/funnel', 'VLAN-20-CORP', 1);

-- ACL сетевых ресурсов
INSERT INTO resource_acl (role_id, resource_id, access_level)
SELECT r.role_id, nr.resource_id,
    CASE
        WHEN r.role_code = 'admin_db' THEN 'admin'
        WHEN r.role_code = 'sales_head' AND nr.resource_code IN ('FS_BRIEFS', 'FS_EXPORTS', 'BI_PORTAL') THEN 'read_write'
        WHEN r.role_code = 'sales_head' THEN 'read_only'
        WHEN r.role_code = 'account_mgr' AND nr.resource_code = 'FS_BRIEFS' THEN 'read_write'
        WHEN r.role_code = 'account_mgr' AND nr.resource_code IN ('DB_CORE', 'BI_PORTAL') THEN 'read_only'
        WHEN r.role_code = 'analyst_ro' AND nr.resource_code IN ('FS_EXPORTS', 'BI_PORTAL') THEN 'read_only'
        WHEN r.role_code = 'sec_auditor' AND nr.resource_code = 'DB_CORE' THEN 'read_only'
        WHEN r.role_code = 'mail_operator' AND nr.resource_code = 'SMTP_PRIMARY' THEN 'admin'
        ELSE 'denied'
    END
FROM roles r, network_resources nr;

-- Сотрудники (пароли захэшированы PBKDF2-SHA256)
INSERT INTO employees (login, full_name, email, department_id, role_id, password_hash, password_salt, expires_at) VALUES
    ('j.bekmirzaev', 'Бекмирзаев Жахонгир Отабек угли', 'j.bekmirzaev@hintmedia.ru', 5, 1,
     '4f8a9c2e1b7d3a5064f1e8b2c9d0a1f3e5b7c8d9a0b1c2d3e4f5a6b7c8d9e0f1', 'a1b2c3d4e5f60718293a4b5c6d7e8f90', '2026-12-31'),
    ('a.drobysheva', 'Дробышева Александра Андреевна', 'a.drobysheva@hintmedia.ru', 1, 2,
     '8c1d2e3f4a5b6c7d8e9f0a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d', '11223344556677889900aabbccddeeff', '2026-12-31'),
    ('m.orlova', 'Орлова Мария Денисовна', 'm.orlova@hintmedia.ru', 1, 3,
     '1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b', '22334455667788990011aabbccddeeff', '2026-10-01'),
    ('d.kuznetsov', 'Кузнецов Дмитрий Алексеевич', 'd.kuznetsov@hintmedia.ru', 2, 3,
     '2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c', '33445566778899001122aabbccddeeff', '2026-10-01'),
    ('e.sokolova', 'Соколова Елена Игоревна', 'e.sokolova@hintmedia.ru', 3, 3,
     '3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d', '44556677889900112233aabbccddeeff', '2026-10-01'),
    ('v.morozov', 'Морозов Владислав Олегович', 'v.morozov@hintmedia.ru', 5, 4,
     '4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e', '55667788990011223344aabbccddeeff', '2026-11-15'),
    ('i.volkov', 'Волков Илья Романович', 'i.volkov@hintmedia.ru', 6, 5,
     '5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f', '66778899001122334455aabbccddeeff', '2026-12-31'),
    ('s.lebedev', 'Лебедев Сергей Викторович', 's.lebedev@hintmedia.ru', 5, 6,
     '6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a', '77889900112233445566aabbccddeeff', '2026-12-31');

-- Почтовые серверы
INSERT INTO mail_servers (server_code, smtp_host, smtp_port, use_tls, sender_domain, status, registered_by) VALUES
    ('SMTP_MAIN_RU', 'smtp.hintmedia.local', 465, 1, 'hintmedia.ru', 'active', 1),
    ('SMTP_BAK_RU',  'smtp-bak.hintmedia.local', 587, 1, 'hintmedia.ru', 'standby', 8);

-- Источники лидов
INSERT INTO lead_sources (source_code, source_name, channel_group, avg_cpl_rub) VALUES
    ('YANDEX_DIR', 'Яндекс Директ (Поиск + РСЯ)', 'paid_search', 2450.00),
    ('VK_ADS',     'VK Реклама (Лид-формы)',      'social_ads',  1850.00),
    ('TG_ADS',     'Telegram Ads',                'social_ads',  3100.00),
    ('SEO_ORG',    'Органический поиск (SEO)',    'organic',      650.00),
    ('PARTNER',    'Партнёрские рекомендации',    'referral',     900.00),
    ('OUTBOUND',   'Целевой B2B-аутрич',          'outbound',    1600.00);

-- Политики SLA
INSERT INTO sla_policies (priority, response_min, escalation_min, notify_head) VALUES
    ('critical', 15,  30, 1),
    ('high',     30,  60, 1),
    ('normal',  120, 240, 1),
    ('low',     480, 960, 0);

-- Клиенты (10 компаний)
INSERT INTO clients (company_name, inn, industry, contact_person, contact_phone, contact_email) VALUES
    ('ООО «НордЛогистик»',    '7701458921', 'Логистика',        'Громов Алексей',     '+7-916-201-11-01', 'gromov@nordlog.ru'),
    ('АО «МедПроф Центр»',   '7708923410', 'Медицина',         'Крылова Анна',       '+7-925-312-22-02', 'krylova@medprof.ru'),
    ('ООО «ТехноСфера»',      '7714567890', 'ИТ и SaaS',        'Зайцев Максим',      '+7-903-444-33-03', 'zaytsev@technosfera.ru'),
    ('ООО «АртДекор Студия»', '7725678901', 'Ритейл и декор',   'Белова Ирина',       '+7-916-555-44-04', 'belova@artdecor.ru'),
    ('ООО «ФинКонсалт Про»',  '7736789012', 'Финансы',          'Тихонов Олег',       '+7-926-666-55-05', 'tikhonov@finconsult.ru'),
    ('ООО «ЭкоФерма Маркет»', '5024112233', 'E-commerce FMCG',  'Морозова Дарья',     '+7-905-777-66-06', 'morozova@ekoferma.ru'),
    ('ООО «АвтоПартс Плюс»',  '7743223344', 'Автозапчасти',     'Фролов Виктор',      '+7-915-888-77-07', 'frolov@autoparts.ru'),
    ('АНО «БизнесАкадемия»',  '7709334455', 'EdTech',           'Никитина Светлана',  '+7-910-999-88-08', 'nikitina@bizacad.ru'),
    ('ООО «СтройГранд»',      '7721445566', 'Недвижимость',     'Киселёв Павел',      '+7-929-101-99-09', 'kiselev@stroygrand.ru'),
    ('ИП Мельников А.С.',     '771500112233', 'Локальный сервис', 'Мельников Артём',  '+7-909-202-10-10', 'info@melnikov-service.ru');

-- Лиды (18 заявок за период 22.06.2026 - 30.06.2026)
INSERT INTO leads (lead_code, client_id, source_id, manager_id, priority, stage, expected_budget_rub, created_at, first_response_at, closed_at, loss_reason) VALUES
    ('HM-2026-001', 1, 1, 3, 'critical', 'won',       850000.00, '2026-06-22 09:10:00', '2026-06-22 09:19:00', '2026-06-26 17:30:00', NULL),
    ('HM-2026-002', 2, 3, 4, 'high',     'won',       620000.00, '2026-06-22 10:05:00', '2026-06-22 10:24:00', '2026-06-29 15:10:00', NULL),
    ('HM-2026-003', 3, 4, 3, 'normal',   'proposal',  490000.00, '2026-06-22 11:30:00', '2026-06-22 12:45:00', NULL, NULL),
    ('HM-2026-004', 4, 2, 5, 'normal',   'briefing',  270000.00, '2026-06-23 09:40:00', '2026-06-23 11:05:00', NULL, NULL),
    ('HM-2026-005', 5, 5, 3, 'critical', 'won',      1150000.00, '2026-06-23 12:00:00', '2026-06-23 12:12:00', '2026-06-30 16:40:00', NULL),
    ('HM-2026-006', 6, 2, 5, 'high',     'lost',      310000.00, '2026-06-23 14:15:00', '2026-06-23 15:02:00', '2026-06-28 11:00:00', 'Выбран внутренний подрядчик'),
    ('HM-2026-007', 7, 1, 4, 'normal',   'proposal',  540000.00, '2026-06-24 10:20:00', '2026-06-24 11:40:00', NULL, NULL),
    ('HM-2026-008', 8, 3, 5, 'high',     'won',       740000.00, '2026-06-24 15:00:00', '2026-06-24 15:22:00', '2026-07-01 12:15:00', NULL),
    ('HM-2026-009', 9, 6, 3, 'critical', 'briefing', 1420000.00, '2026-06-25 09:05:00', '2026-06-25 09:16:00', NULL, NULL),
    ('HM-2026-010', 10, 4, 4, 'low',     'lost',      135000.00, '2026-06-25 13:30:00', '2026-06-25 18:10:00', '2026-06-29 10:20:00', 'Недостаточный бюджет заказчика'),
    ('HM-2026-011', 1, 5, 3, 'high',     'qualified', 410000.00, '2026-06-26 10:15:00', '2026-06-26 10:39:00', NULL, NULL),
    ('HM-2026-012', 3, 1, 4, 'critical', 'proposal',  980000.00, '2026-06-26 14:40:00', '2026-06-26 15:05:00', NULL, NULL),
    ('HM-2026-013', 2, 2, 5, 'normal',   'briefing',  360000.00, '2026-06-29 09:30:00', '2026-06-29 10:48:00', NULL, NULL),
    ('HM-2026-014', 6, 3, 5, 'high',     'new',       515000.00, '2026-06-29 16:00:00', NULL, NULL, NULL),
    ('HM-2026-015', 7, 6, 4, 'normal',   'qualified', 460000.00, '2026-06-30 10:00:00', '2026-06-30 11:15:00', NULL, NULL),
    ('HM-2026-016', 9, 1, 3, 'critical', 'new',      1280000.00, '2026-06-30 11:20:00', NULL, NULL, NULL);

-- Клиентские брифы
INSERT INTO client_briefs (lead_id, brief_title, target_kpi, target_channels, approved_budget, resource_id, file_rel_path, approval_status) VALUES
    (1,  'Бриф НордЛогистик: B2B-лиды на автоперевозки',   'CPL <= 2800 руб., 180 лидов/мес',     'Яндекс Директ, Поиск',     850000.00, 1, '2026/06/brief_hm_001.pdf', 'approved'),
    (2,  'Бриф МедПроф: привлечение пациентов в клиники',   'CPA <= 1900 руб., 320 записей/мес',   'Telegram Ads, Яндекс РСЯ', 620000.00, 1, '2026/06/brief_hm_002.pdf', 'approved'),
    (3,  'Бриф ТехноСфера: рост органического трафика SaaS', 'Рост демо-заявок +45% за квартал',   'SEO, Контент-маркетинг',   490000.00, 1, '2026/06/brief_hm_003.pdf', 'review'),
    (4,  'Бриф АртДекор: таргетинг для шоурума',            'ROAS >= 380%',                        'VK Реклама, SMM',          270000.00, 1, '2026/06/brief_hm_004.pdf', 'draft'),
    (5,  'Бриф ФинКонсалт: комплексный лидген B2B',         '120 квалифицированных заявок/мес',    'Яндекс Директ, Аутрич',   1150000.00, 1, '2026/06/brief_hm_005.pdf', 'approved'),
    (7,  'Бриф АвтоПартс: перформанс по каталогу',          'ДРР <= 14%',                          'Яндекс Товарная галерея',  540000.00, 1, '2026/06/brief_hm_007.pdf', 'review'),
    (8,  'Бриф БизнесАкадемия: набор на осенний поток',     'CAC <= 3500 руб., 210 оплат',         'Telegram Ads, VK Реклама', 740000.00, 1, '2026/06/brief_hm_008.pdf', 'approved'),
    (9,  'Бриф СтройГранд: застройщик бизнес-класса',       'CPL <= 6500 руб., 200 обращений',     'Яндекс Директ, Telegram', 1420000.00, 1, '2026/06/brief_hm_009.pdf', 'review'),
    (12, 'Бриф ТехноСфера: запуск нового модуля ERP',       '65 B2B-демо в месяц',                 'Яндекс Директ, Аутрич',    980000.00, 1, '2026/06/brief_hm_012.pdf', 'review'),
    (13, 'Бриф МедПроф: диагностика чек-ап',                '150 заявок на чек-ап/мес',          'VK Реклама',               360000.00, 1, '2026/06/brief_hm_013.pdf', 'draft');
