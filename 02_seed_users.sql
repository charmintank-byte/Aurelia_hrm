-- ============================================================
-- AURELIA HRM — SEED DEPARTMENTS, 3 ROLES & SAMPLE DATA
-- Replace the 3 UUID placeholders with real Auth User UIDs!
-- ============================================================

INSERT INTO departments (name, cost_center) VALUES
    ('People & HR', 'CC-100'),
    ('Product Design', 'CC-200'),
    ('Engineering', 'CC-300')
ON CONFLICT (name) DO NOTHING;

-- 1. HR Admin
INSERT INTO employees (auth_user_id, employee_code, first_name, last_name, work_email, phone, job_title, department_id, location, role)
VALUES (
    'PASTE-HR-AUTH-UID',
    'AUR-1001', 'Marcus', 'Vance', 'hr@aurelia.io', '+91 98250 10001',
    'VP of People', (SELECT id FROM departments WHERE name = 'People & HR'),
    'Ahmedabad, IN', 'hr_admin'
);

-- 2. Manager (reports to Marcus)
INSERT INTO employees (auth_user_id, employee_code, first_name, last_name, work_email, phone, job_title, department_id, manager_id, location, role)
VALUES (
    'PASTE-MANAGER-AUTH-UID',
    'AUR-1012', 'Priya', 'Nair', 'manager@aurelia.io', '+91 98250 10012',
    'Design Director', (SELECT id FROM departments WHERE name = 'Product Design'),
    (SELECT id FROM employees WHERE work_email = 'hr@aurelia.io'),
    'Bengaluru, IN', 'manager'
);

-- 3. Employee (reports to Priya)
INSERT INTO employees (auth_user_id, employee_code, first_name, last_name, work_email, phone, job_title, department_id, manager_id, location, role)
VALUES (
    'PASTE-EMPLOYEE-AUTH-UID',
    'AUR-1042', 'Elena', 'Rostova', 'elena@aurelia.io', '+91 98250 10042',
    'Senior Product Designer', (SELECT id FROM departments WHERE name = 'Product Design'),
    (SELECT id FROM employees WHERE work_email = 'manager@aurelia.io'),
    'Ahmedabad, IN', 'employee'
);

-- Compensation records for all 3 users
INSERT INTO employee_compensation (employee_id, annual_salary, contribution_401k_pct, bank_name, bank_account_last4)
VALUES
    ((SELECT id FROM employees WHERE work_email = 'hr@aurelia.io'),       185000.00, 10.00, 'HDFC Corporate', '9012'),
    ((SELECT id FROM employees WHERE work_email = 'manager@aurelia.io'),  162000.00,  8.00, 'ICICI Wealth',   '7741'),
    ((SELECT id FROM employees WHERE work_email = 'elena@aurelia.io'),    142000.00,  8.00, 'HDFC Preferred', '4821');

-- Current year leave balances for all 3 users
INSERT INTO leave_balances (employee_id, type, total_days, used_days)
SELECT e.id, t.type::leave_type, t.days, 0
FROM employees e
CROSS JOIN (VALUES ('annual', 20), ('sick', 10), ('personal', 5)) AS t(type, days)
ON CONFLICT (employee_id, year, type) DO NOTHING;

-- Sample payslips
INSERT INTO payslips (employee_id, pay_period_start, pay_period_end, pay_date, gross_pay, federal_tax, state_tax, deduction_401k, health_insurance, net_pay)
SELECT id, '2026-11-01', '2026-11-30', '2026-11-30', 11833.33, 2130.00, 450.00, 946.67, 220.00, 8086.66
FROM employees WHERE work_email = 'elena@aurelia.io';

INSERT INTO payslips (employee_id, pay_period_start, pay_period_end, pay_date, gross_pay, federal_tax, state_tax, deduction_401k, health_insurance, net_pay)
SELECT id, '2026-11-01', '2026-11-30', '2026-11-30', 15416.67, 3083.33, 616.67, 1541.67, 220.00, 9955.00
FROM employees WHERE work_email = 'hr@aurelia.io';

-- Company announcement
INSERT INTO announcements (title, body, author_id, pinned)
SELECT
    'Welcome to Aurelia HR Workspace',
    'Attendance check-ins, leave approvals, payslips, and private HR documents are now live on PostgreSQL.',
    id, true
FROM employees WHERE work_email = 'hr@aurelia.io';