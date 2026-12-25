-- ============================================================
-- AURELIA HRM — COMPLETE PRODUCTION SCHEMA, RLS & STORAGE
-- ============================================================
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- 1. ENUMS
CREATE TYPE user_role AS ENUM ('employee', 'manager', 'hr_admin');
CREATE TYPE employment_status AS ENUM ('active', 'on_leave', 'terminated');
CREATE TYPE work_mode AS ENUM ('office', 'remote');
CREATE TYPE attendance_status AS ENUM ('present', 'late', 'half_day', 'absent');
CREATE TYPE leave_type AS ENUM ('annual', 'sick', 'personal', 'parental');
CREATE TYPE leave_status AS ENUM ('pending', 'approved', 'declined', 'cancelled');
CREATE TYPE payslip_status AS ENUM ('draft', 'paid');

-- 2. TABLES
CREATE TABLE departments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL UNIQUE,
    cost_center TEXT,
    created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE employees (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    auth_user_id UUID UNIQUE REFERENCES auth.users(id) ON DELETE SET NULL,
    employee_code TEXT NOT NULL UNIQUE,
    first_name TEXT NOT NULL,
    last_name TEXT NOT NULL,
    work_email TEXT NOT NULL UNIQUE,
    phone TEXT,
    job_title TEXT NOT NULL,
    department_id UUID REFERENCES departments(id) ON DELETE SET NULL,
    manager_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    location TEXT DEFAULT 'Ahmedabad, IN',
    role user_role NOT NULL DEFAULT 'employee',
    status employment_status NOT NULL DEFAULT 'active',
    hire_date DATE NOT NULL DEFAULT CURRENT_DATE,
    emergency_contact_name TEXT,
    emergency_contact_phone TEXT,
    two_factor_enabled BOOLEAN NOT NULL DEFAULT false,
    login_alerts_enabled BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ DEFAULT now(),
    updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE employee_compensation (
    employee_id UUID PRIMARY KEY REFERENCES employees(id) ON DELETE CASCADE,
    annual_salary NUMERIC(12, 2) NOT NULL DEFAULT 0,
    pay_frequency TEXT NOT NULL DEFAULT 'monthly',
    contribution_401k_pct NUMERIC(4, 2) NOT NULL DEFAULT 6.00
        CHECK (contribution_401k_pct >= 0 AND contribution_401k_pct <= 25),
    bank_name TEXT,
    bank_account_last4 TEXT,
    tax_filing_status TEXT DEFAULT 'single',
    updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE attendance_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    work_date DATE NOT NULL DEFAULT (now() AT TIME ZONE 'Asia/Kolkata')::DATE,
    clock_in TIMESTAMPTZ NOT NULL DEFAULT now(),
    clock_out TIMESTAMPTZ,
    mode work_mode NOT NULL DEFAULT 'office',
    status attendance_status NOT NULL DEFAULT 'present',
    notes TEXT,
    created_at TIMESTAMPTZ DEFAULT now(),
    UNIQUE (employee_id, work_date)
);

CREATE TABLE leave_balances (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    year INT NOT NULL DEFAULT EXTRACT(YEAR FROM CURRENT_DATE)::INT,
    type leave_type NOT NULL,
    total_days NUMERIC(5, 1) NOT NULL,
    used_days NUMERIC(5, 1) NOT NULL DEFAULT 0,
    UNIQUE (employee_id, year, type)
);

CREATE TABLE leave_requests (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    type leave_type NOT NULL,
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    business_days NUMERIC(5, 1) NOT NULL CHECK (business_days > 0),
    reason TEXT,
    status leave_status NOT NULL DEFAULT 'pending',
    reviewed_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    reviewed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT now(),
    CHECK (end_date >= start_date)
);

CREATE TABLE payslips (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    pay_period_start DATE NOT NULL,
    pay_period_end DATE NOT NULL,
    pay_date DATE NOT NULL,
    gross_pay NUMERIC(12, 2) NOT NULL,
    federal_tax NUMERIC(12, 2) NOT NULL DEFAULT 0,
    state_tax NUMERIC(12, 2) NOT NULL DEFAULT 0,
    deduction_401k NUMERIC(12, 2) NOT NULL DEFAULT 0,
    health_insurance NUMERIC(12, 2) NOT NULL DEFAULT 0,
    net_pay NUMERIC(12, 2) NOT NULL,
    status payslip_status NOT NULL DEFAULT 'paid',
    created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE employee_documents (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    category TEXT NOT NULL DEFAULT 'general',
    file_path TEXT NOT NULL,
    uploaded_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE announcements (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    author_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    pinned BOOLEAN DEFAULT false,
    created_at TIMESTAMPTZ DEFAULT now()
);

-- 3. INDEXES & SAFE DIRECTORY VIEW
CREATE INDEX idx_attendance_emp_date ON attendance_logs(employee_id, work_date DESC);
CREATE INDEX idx_leave_req_emp_status ON leave_requests(employee_id, status);
CREATE INDEX idx_payslips_emp_date ON payslips(employee_id, pay_date DESC);

CREATE OR REPLACE VIEW directory_view
WITH (security_invoker = true) AS
SELECT
    e.id,
    e.employee_code,
    e.first_name,
    e.last_name,
    e.work_email,
    e.phone,
    e.job_title,
    d.name AS department_name,
    e.location,
    e.role,
    e.status,
    e.hire_date,
    m.first_name || ' ' || m.last_name AS manager_name
FROM employees e
LEFT JOIN departments d ON d.id = e.department_id
LEFT JOIN employees m ON m.id = e.manager_id
WHERE e.status <> 'terminated';

GRANT SELECT ON directory_view TO authenticated;

-- 4. SECURITY HELPER FUNCTIONS (avoids RLS recursion)
CREATE OR REPLACE FUNCTION public.current_employee_id()
RETURNS UUID AS $$
    SELECT id FROM public.employees WHERE auth_user_id = auth.uid() LIMIT 1;
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.current_employee_role()
RETURNS user_role AS $$
    SELECT role FROM public.employees WHERE auth_user_id = auth.uid() LIMIT 1;
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.is_hr_admin()
RETURNS BOOLEAN AS $$
    SELECT COALESCE(public.current_employee_role() = 'hr_admin', false);
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.is_manager_of(target_emp_id UUID)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.employees
        WHERE id = target_emp_id
          AND manager_id = public.current_employee_id()
    );
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public;

-- 5. BUSINESS LOGIC TRIGGERS
-- A. Auto-flag late clock-ins after 09:15 IST
CREATE OR REPLACE FUNCTION evaluate_shift_status()
RETURNS TRIGGER AS $$
DECLARE
    local_time TIME;
BEGIN
    local_time := (NEW.clock_in AT TIME ZONE 'Asia/Kolkata')::TIME;
    IF local_time > TIME '09:15:00' THEN
        NEW.status := 'late';
    ELSE
        NEW.status := 'present';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_shift_status
BEFORE INSERT ON attendance_logs
FOR EACH ROW EXECUTE FUNCTION evaluate_shift_status();

-- B. Prevent leave overdraft on insert
CREATE OR REPLACE FUNCTION validate_leave_balance()
RETURNS TRIGGER AS $$
DECLARE
    available NUMERIC;
BEGIN
    SELECT (total_days - used_days) INTO available
    FROM leave_balances
    WHERE employee_id = NEW.employee_id
      AND type = NEW.type
      AND year = EXTRACT(YEAR FROM NEW.start_date)::INT;

    IF available IS NULL OR available < NEW.business_days THEN
        RAISE EXCEPTION 'Insufficient % leave balance (available: %, requested: %)',
            NEW.type, COALESCE(available, 0), NEW.business_days;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_validate_leave
BEFORE INSERT ON leave_requests
FOR EACH ROW EXECUTE FUNCTION validate_leave_balance();

-- C. Auto-deduct leave balance when approved
CREATE OR REPLACE FUNCTION deduct_leave_on_approval()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.status <> 'approved' AND NEW.status = 'approved' THEN
        UPDATE leave_balances
        SET used_days = used_days + NEW.business_days
        WHERE employee_id = NEW.employee_id
          AND type = NEW.type
          AND year = EXTRACT(YEAR FROM NEW.start_date)::INT;
        NEW.reviewed_at := now();
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_deduct_leave
BEFORE UPDATE ON leave_requests
FOR EACH ROW EXECUTE FUNCTION deduct_leave_on_approval();

-- D. Prevent non-HR employees from altering their own salary or bank details
CREATE OR REPLACE FUNCTION guard_compensation_update()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_hr_admin() THEN
        NEW.annual_salary := OLD.annual_salary;
        NEW.pay_frequency := OLD.pay_frequency;
        NEW.bank_name := OLD.bank_name;
        NEW.bank_account_last4 := OLD.bank_account_last4;
        NEW.tax_filing_status := OLD.tax_filing_status;
    END IF;
    NEW.updated_at := now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_guard_comp
BEFORE UPDATE ON employee_compensation
FOR EACH ROW EXECUTE FUNCTION guard_compensation_update();

-- 6. ROW-LEVEL SECURITY (3-TIER RBAC)
ALTER TABLE departments ENABLE ROW LEVEL SECURITY;
ALTER TABLE employees ENABLE ROW LEVEL SECURITY;
ALTER TABLE employee_compensation ENABLE ROW LEVEL SECURITY;
ALTER TABLE attendance_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE leave_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE leave_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE payslips ENABLE ROW LEVEL SECURITY;
ALTER TABLE employee_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE announcements ENABLE ROW LEVEL SECURITY;

-- Departments & Announcements
CREATE POLICY "read_departments" ON departments FOR SELECT TO authenticated USING (true);
CREATE POLICY "hr_departments" ON departments FOR ALL TO authenticated USING (is_hr_admin());

CREATE POLICY "read_announcements" ON announcements FOR SELECT TO authenticated USING (true);
CREATE POLICY "hr_announcements" ON announcements FOR ALL TO authenticated USING (is_hr_admin());

-- Employees
CREATE POLICY "read_employees" ON employees FOR SELECT TO authenticated USING (true);
CREATE POLICY "self_update_employee" ON employees FOR UPDATE TO authenticated
    USING (auth_user_id = auth.uid())
    WITH CHECK (auth_user_id = auth.uid() AND role = public.current_employee_role());
CREATE POLICY "hr_manage_employees" ON employees FOR ALL TO authenticated USING (is_hr_admin());

-- Compensation (Strictly private)
CREATE POLICY "comp_select" ON employee_compensation FOR SELECT TO authenticated
    USING (employee_id = current_employee_id() OR is_hr_admin());
CREATE POLICY "comp_self_update" ON employee_compensation FOR UPDATE TO authenticated
    USING (employee_id = current_employee_id())
    WITH CHECK (employee_id = current_employee_id());
CREATE POLICY "comp_hr_all" ON employee_compensation FOR ALL TO authenticated USING (is_hr_admin());

-- Attendance (Own + Direct Reports for Managers + All for HR)
CREATE POLICY "attendance_select" ON attendance_logs FOR SELECT TO authenticated
    USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
CREATE POLICY "attendance_insert" ON attendance_logs FOR INSERT TO authenticated
    WITH CHECK (employee_id = current_employee_id() OR is_hr_admin());
CREATE POLICY "attendance_update" ON attendance_logs FOR UPDATE TO authenticated
    USING (employee_id = current_employee_id() OR is_hr_admin());

-- Leave Balances & Requests
CREATE POLICY "balances_select" ON leave_balances FOR SELECT TO authenticated
    USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
CREATE POLICY "balances_hr_all" ON leave_balances FOR ALL TO authenticated USING (is_hr_admin());

CREATE POLICY "leave_req_select" ON leave_requests FOR SELECT TO authenticated
    USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
CREATE POLICY "leave_req_insert" ON leave_requests FOR INSERT TO authenticated
    WITH CHECK (employee_id = current_employee_id());
CREATE POLICY "leave_req_review" ON leave_requests FOR UPDATE TO authenticated
    USING (is_manager_of(employee_id) OR is_hr_admin());

-- Payslips & Documents (Strictly private)
CREATE POLICY "payslips_select" ON payslips FOR SELECT TO authenticated
    USING (employee_id = current_employee_id() OR is_hr_admin());
CREATE POLICY "payslips_hr_all" ON payslips FOR ALL TO authenticated USING (is_hr_admin());

CREATE POLICY "docs_select" ON employee_documents FOR SELECT TO authenticated
    USING (employee_id = current_employee_id() OR is_hr_admin());
CREATE POLICY "docs_insert" ON employee_documents FOR INSERT TO authenticated
    WITH CHECK (employee_id = current_employee_id() OR is_hr_admin());
CREATE POLICY "docs_delete" ON employee_documents FOR DELETE TO authenticated
    USING (employee_id = current_employee_id() OR is_hr_admin());

-- 7. PRIVATE FILE STORAGE BUCKET
INSERT INTO storage.buckets (id, name, public)
VALUES ('hr-documents', 'hr-documents', false)
ON CONFLICT (id) DO NOTHING;

CREATE POLICY "vault_select" ON storage.objects FOR SELECT TO authenticated
    USING (
        bucket_id = 'hr-documents'
        AND ((storage.foldername(name))[1] = public.current_employee_id()::text OR public.is_hr_admin())
    );

CREATE POLICY "vault_insert" ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'hr-documents'
        AND ((storage.foldername(name))[1] = public.current_employee_id()::text OR public.is_hr_admin())
    );

CREATE POLICY "vault_delete" ON storage.objects FOR DELETE TO authenticated
    USING (
        bucket_id = 'hr-documents'
        AND ((storage.foldername(name))[1] = public.current_employee_id()::text OR public.is_hr_admin())
    );