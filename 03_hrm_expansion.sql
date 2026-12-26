-- Aurelia HRM feature expansion. Run after 01_schema_and_security.sql.
-- Safe to re-run: types/tables/indexes are guarded and policies/triggers are replaced.

BEGIN;

DO $$ BEGIN CREATE TYPE hr_ticket_status AS ENUM ('open', 'in_progress', 'waiting_employee', 'resolved', 'closed');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE expense_status AS ENUM ('pending', 'approved', 'declined', 'reimbursed');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE candidate_stage AS ENUM ('applied', 'screening', 'interview', 'offer', 'hired', 'rejected', 'withdrawn');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE checklist_status AS ENUM ('not_started', 'in_progress', 'blocked', 'completed');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE goal_status AS ENUM ('active', 'completed', 'paused');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE course_status AS ENUM ('not_started', 'in_progress', 'completed');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Existing employee files gain expiry and acknowledgement metadata.
ALTER TABLE employee_documents ADD COLUMN IF NOT EXISTS expires_on DATE;
ALTER TABLE employee_documents ADD COLUMN IF NOT EXISTS document_type TEXT NOT NULL DEFAULT 'personal';
ALTER TABLE employee_documents ADD COLUMN IF NOT EXISTS requires_acknowledgment BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE employees ADD COLUMN IF NOT EXISTS termination_date DATE;

-- Payroll keeps the original tax columns and adds India-friendly statutory lines.
ALTER TABLE payslips ADD COLUMN IF NOT EXISTS bonus NUMERIC(12, 2) NOT NULL DEFAULT 0;
ALTER TABLE payslips ADD COLUMN IF NOT EXISTS pf_deduction NUMERIC(12, 2) NOT NULL DEFAULT 0;
ALTER TABLE payslips ADD COLUMN IF NOT EXISTS pt_deduction NUMERIC(12, 2) NOT NULL DEFAULT 0;
ALTER TABLE payslips ADD COLUMN IF NOT EXISTS tds_deduction NUMERIC(12, 2) NOT NULL DEFAULT 0;
ALTER TABLE payslips ADD COLUMN IF NOT EXISTS other_deductions NUMERIC(12, 2) NOT NULL DEFAULT 0;
ALTER TABLE employee_compensation ADD COLUMN IF NOT EXISTS voluntary_pf_pct NUMERIC(4, 2) NOT NULL DEFAULT 0
    CHECK (voluntary_pf_pct >= 0 AND voluntary_pf_pct <= 25);

CREATE TABLE IF NOT EXISTS employment_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    job_title TEXT NOT NULL,
    department_id UUID REFERENCES departments(id) ON DELETE SET NULL,
    manager_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    location TEXT,
    effective_from DATE NOT NULL,
    effective_to DATE,
    change_note TEXT,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (effective_to IS NULL OR effective_to >= effective_from)
);

CREATE TABLE IF NOT EXISTS hr_tickets (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    category TEXT NOT NULL DEFAULT 'general',
    subject TEXT NOT NULL,
    description TEXT NOT NULL,
    priority TEXT NOT NULL DEFAULT 'normal' CHECK (priority IN ('low', 'normal', 'high')),
    status hr_ticket_status NOT NULL DEFAULT 'open',
    assigned_to UUID REFERENCES employees(id) ON DELETE SET NULL,
    hr_response TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    closed_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS expense_claims (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    category TEXT NOT NULL,
    merchant TEXT,
    spend_date DATE NOT NULL,
    amount NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
    currency TEXT NOT NULL DEFAULT 'INR',
    description TEXT NOT NULL,
    receipt_path TEXT,
    status expense_status NOT NULL DEFAULT 'pending',
    reviewer_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    review_note TEXT,
    reviewed_at TIMESTAMPTZ,
    reimbursed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS company_holidays (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    holiday_date DATE NOT NULL,
    name TEXT NOT NULL,
    location TEXT NOT NULL DEFAULT 'All locations',
    notes TEXT,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (holiday_date, location)
);

CREATE OR REPLACE FUNCTION public.recalculate_leave_business_days()
RETURNS TRIGGER AS $$
DECLARE
    employee_location TEXT;
    counted_days INT;
BEGIN
    SELECT location INTO employee_location FROM public.employees WHERE id = NEW.employee_id;
    SELECT COUNT(*) INTO counted_days
    FROM generate_series(NEW.start_date, NEW.end_date, INTERVAL '1 day') AS calendar_day(day_value)
    WHERE EXTRACT(ISODOW FROM calendar_day.day_value) < 6
      AND NOT EXISTS (
          SELECT 1 FROM public.company_holidays h
          WHERE h.holiday_date = calendar_day.day_value::DATE
            AND (h.location = 'All locations' OR lower(h.location) = lower(COALESCE(employee_location, '')))
      );
    NEW.business_days := counted_days;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_00_recalculate_leave_days ON leave_requests;
CREATE TRIGGER trg_00_recalculate_leave_days BEFORE INSERT OR UPDATE ON leave_requests
FOR EACH ROW EXECUTE FUNCTION public.recalculate_leave_business_days();

CREATE TABLE IF NOT EXISTS shift_assignments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    shift_date DATE NOT NULL,
    starts_at TIME NOT NULL,
    ends_at TIME NOT NULL,
    mode work_mode NOT NULL DEFAULT 'office',
    notes TEXT,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (ends_at > starts_at),
    UNIQUE (employee_id, shift_date)
);

CREATE TABLE IF NOT EXISTS company_documents (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID REFERENCES employees(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    category TEXT NOT NULL DEFAULT 'policy',
    description TEXT,
    file_path TEXT NOT NULL UNIQUE,
    expires_on DATE,
    requires_acknowledgment BOOLEAN NOT NULL DEFAULT false,
    published BOOLEAN NOT NULL DEFAULT true,
    uploaded_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE company_documents ADD COLUMN IF NOT EXISTS employee_id UUID REFERENCES employees(id) ON DELETE CASCADE;

CREATE TABLE IF NOT EXISTS document_acknowledgments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    document_id UUID NOT NULL REFERENCES company_documents(id) ON DELETE CASCADE,
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    acknowledged_name TEXT NOT NULL,
    accepted BOOLEAN NOT NULL DEFAULT true CHECK (accepted),
    signed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (document_id, employee_id)
);

CREATE TABLE IF NOT EXISTS benefit_plans (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    category TEXT NOT NULL DEFAULT 'health',
    description TEXT NOT NULL DEFAULT '',
    employee_cost NUMERIC(12, 2) NOT NULL DEFAULT 0,
    employer_cost NUMERIC(12, 2) NOT NULL DEFAULT 0,
    currency TEXT NOT NULL DEFAULT 'INR',
    enrollment_opens DATE,
    enrollment_closes DATE,
    active BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (enrollment_closes IS NULL OR enrollment_opens IS NULL OR enrollment_closes >= enrollment_opens)
);

CREATE TABLE IF NOT EXISTS benefit_enrollments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    plan_id UUID NOT NULL REFERENCES benefit_plans(id) ON DELETE CASCADE,
    dependents_count INT NOT NULL DEFAULT 0 CHECK (dependents_count >= 0),
    status TEXT NOT NULL DEFAULT 'enrolled' CHECK (status IN ('enrolled', 'waived', 'pending')),
    enrolled_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (employee_id, plan_id)
);

CREATE TABLE IF NOT EXISTS job_openings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    department_id UUID REFERENCES departments(id) ON DELETE SET NULL,
    hiring_manager_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    location TEXT,
    employment_type TEXT NOT NULL DEFAULT 'full_time',
    description TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('draft', 'open', 'paused', 'closed')),
    opened_at DATE NOT NULL DEFAULT CURRENT_DATE,
    closes_on DATE,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS job_candidates (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    opening_id UUID NOT NULL REFERENCES job_openings(id) ON DELETE CASCADE,
    full_name TEXT NOT NULL,
    email TEXT NOT NULL,
    phone TEXT,
    source TEXT NOT NULL DEFAULT 'direct',
    resume_path TEXT,
    stage candidate_stage NOT NULL DEFAULT 'applied',
    recruiter_notes TEXT,
    applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    stage_changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE job_candidates ADD COLUMN IF NOT EXISTS stage_changed_at TIMESTAMPTZ NOT NULL DEFAULT now();

CREATE TABLE IF NOT EXISTS candidate_interviews (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    candidate_id UUID NOT NULL REFERENCES job_candidates(id) ON DELETE CASCADE,
    interviewer_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    interview_type TEXT NOT NULL DEFAULT 'screening',
    scheduled_at TIMESTAMPTZ NOT NULL,
    meeting_link TEXT,
    status TEXT NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'completed', 'cancelled')),
    interviewer_notes TEXT,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS onboarding_tasks (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    owner_role TEXT NOT NULL DEFAULT 'employee' CHECK (owner_role IN ('employee', 'manager', 'hr_admin')),
    due_date DATE,
    status checklist_status NOT NULL DEFAULT 'not_started',
    completed_at TIMESTAMPTZ,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION public.seed_employee_onboarding_checklist()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO public.employment_history(employee_id, job_title, department_id, manager_id, location, effective_from)
    VALUES (NEW.id, NEW.job_title, NEW.department_id, NEW.manager_id, NEW.location, NEW.hire_date);
    IF NEW.status = 'active' AND NEW.role = 'employee' THEN
        INSERT INTO public.onboarding_tasks(employee_id, title, description, owner_role, due_date)
        VALUES
            (NEW.id, 'Review the employee handbook', 'Read the handbook and acknowledge current company policies.', 'employee', NEW.hire_date + 2),
            (NEW.id, 'Complete your profile', 'Add contact details and an emergency contact in Profile & Vault.', 'employee', NEW.hire_date + 3),
            (NEW.id, 'Confirm payroll details', 'HR will confirm payroll setup and required tax documentation.', 'hr_admin', NEW.hire_date + 3),
            (NEW.id, 'Meet your manager', 'Schedule a first-week goals and team introduction check-in.', 'manager', NEW.hire_date + 5);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_seed_employee_onboarding ON employees;
CREATE TRIGGER trg_seed_employee_onboarding AFTER INSERT ON employees
FOR EACH ROW EXECUTE FUNCTION public.seed_employee_onboarding_checklist();

INSERT INTO employment_history(employee_id, job_title, department_id, manager_id, location, effective_from)
SELECT e.id, e.job_title, e.department_id, e.manager_id, e.location, e.hire_date
FROM employees e
WHERE NOT EXISTS (SELECT 1 FROM employment_history h WHERE h.employee_id = e.id);

CREATE TABLE IF NOT EXISTS offboarding_cases (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    last_working_day DATE NOT NULL,
    reason TEXT,
    equipment_returned BOOLEAN NOT NULL DEFAULT false,
    knowledge_transfer_done BOOLEAN NOT NULL DEFAULT false,
    final_settlement_status TEXT NOT NULL DEFAULT 'pending' CHECK (final_settlement_status IN ('pending', 'in_progress', 'complete')),
    access_revoked_at TIMESTAMPTZ,
    notes TEXT,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS performance_goals (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    due_date DATE,
    progress_percent INT NOT NULL DEFAULT 0 CHECK (progress_percent BETWEEN 0 AND 100),
    status goal_status NOT NULL DEFAULT 'active',
    manager_feedback TEXT,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS learning_courses (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    category TEXT NOT NULL DEFAULT 'development',
    description TEXT NOT NULL DEFAULT '',
    duration_hours NUMERIC(5, 1) NOT NULL DEFAULT 1 CHECK (duration_hours > 0),
    mandatory BOOLEAN NOT NULL DEFAULT false,
    due_date DATE,
    active BOOLEAN NOT NULL DEFAULT true,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS learning_progress (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    course_id UUID NOT NULL REFERENCES learning_courses(id) ON DELETE CASCADE,
    status course_status NOT NULL DEFAULT 'not_started',
    progress_percent INT NOT NULL DEFAULT 0 CHECK (progress_percent BETWEEN 0 AND 100),
    completed_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (employee_id, course_id)
);

CREATE TABLE IF NOT EXISTS recognitions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    from_employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    to_employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    badge TEXT NOT NULL DEFAULT 'Thank you',
    message TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (from_employee_id <> to_employee_id)
);

CREATE TABLE IF NOT EXISTS pulse_surveys (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    question TEXT NOT NULL,
    active BOOLEAN NOT NULL DEFAULT true,
    closes_at TIMESTAMPTZ,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS pulse_responses (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    survey_id UUID NOT NULL REFERENCES pulse_surveys(id) ON DELETE CASCADE,
    employee_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    rating INT NOT NULL CHECK (rating BETWEEN 1 AND 5),
    comment TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (survey_id, employee_id)
);

CREATE TABLE IF NOT EXISTS succession_plans (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    role_title TEXT NOT NULL,
    incumbent_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    successor_id UUID NOT NULL REFERENCES employees(id) ON DELETE CASCADE,
    readiness TEXT NOT NULL DEFAULT 'development' CHECK (readiness IN ('ready_now', 'one_to_two_years', 'development')),
    development_actions TEXT NOT NULL DEFAULT '',
    review_date DATE,
    created_by UUID REFERENCES employees(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (incumbent_id IS NULL OR incumbent_id <> successor_id)
);

CREATE TABLE IF NOT EXISTS audit_events (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    actor_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    employee_id UUID REFERENCES employees(id) ON DELETE SET NULL,
    entity_type TEXT NOT NULL,
    entity_id UUID,
    action TEXT NOT NULL,
    details JSONB NOT NULL DEFAULT '{}'::JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_hr_tickets_employee_status ON hr_tickets(employee_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_expense_employee_status ON expense_claims(employee_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_shift_employee_date ON shift_assignments(employee_id, shift_date);
CREATE INDEX IF NOT EXISTS idx_onboarding_employee_status ON onboarding_tasks(employee_id, status);
CREATE INDEX IF NOT EXISTS idx_goal_employee_status ON performance_goals(employee_id, status);
CREATE INDEX IF NOT EXISTS idx_candidate_opening_stage ON job_candidates(opening_id, stage);
CREATE INDEX IF NOT EXISTS idx_audit_created_at ON audit_events(created_at DESC);

-- Keep full employee records scoped while preserving a deliberately limited directory view.
CREATE OR REPLACE FUNCTION public.current_employee_id()
RETURNS UUID AS $$
    SELECT id FROM public.employees
    WHERE auth_user_id = auth.uid() AND status <> 'terminated'
    LIMIT 1;
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.current_employee_role()
RETURNS user_role AS $$
    SELECT role FROM public.employees
    WHERE auth_user_id = auth.uid() AND status <> 'terminated'
    LIMIT 1;
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.is_manager_of(target_emp_id UUID)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.employees
        WHERE id = target_emp_id
          AND manager_id = public.current_employee_id()
          AND status <> 'terminated'
    );
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public;

DROP POLICY IF EXISTS read_employees ON employees;
CREATE POLICY read_employees ON employees FOR SELECT TO authenticated
USING (
    (auth_user_id = auth.uid() AND status <> 'terminated')
    OR is_hr_admin()
);

-- Keep profile self-service from changing HR-owned identity and job fields.
CREATE OR REPLACE FUNCTION public.guard_employee_profile_update()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_hr_admin() THEN
        NEW.auth_user_id := OLD.auth_user_id;
        NEW.employee_code := OLD.employee_code;
        NEW.first_name := OLD.first_name;
        NEW.last_name := OLD.last_name;
        NEW.work_email := OLD.work_email;
        NEW.job_title := OLD.job_title;
        NEW.department_id := OLD.department_id;
        NEW.manager_id := OLD.manager_id;
        NEW.location := OLD.location;
        NEW.role := OLD.role;
        NEW.status := OLD.status;
        NEW.hire_date := OLD.hire_date;
        NEW.termination_date := OLD.termination_date;
        NEW.created_at := OLD.created_at;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_guard_employee_profile_update ON employees;
CREATE TRIGGER trg_guard_employee_profile_update BEFORE UPDATE ON employees
FOR EACH ROW EXECUTE FUNCTION public.guard_employee_profile_update();

-- Compensation self-service can only update the employee's contribution preference.
CREATE OR REPLACE FUNCTION public.guard_compensation_self_update()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_hr_admin() THEN
        NEW.employee_id := OLD.employee_id;
        NEW.annual_salary := OLD.annual_salary;
        NEW.pay_frequency := OLD.pay_frequency;
        NEW.bank_name := OLD.bank_name;
        NEW.bank_account_last4 := OLD.bank_account_last4;
        NEW.tax_filing_status := OLD.tax_filing_status;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_guard_compensation_self_update ON employee_compensation;
CREATE TRIGGER trg_guard_compensation_self_update BEFORE UPDATE ON employee_compensation
FOR EACH ROW EXECUTE FUNCTION public.guard_compensation_self_update();

DROP POLICY IF EXISTS read_departments ON departments;
CREATE POLICY read_departments ON departments FOR SELECT TO authenticated
USING (public.current_employee_id() IS NOT NULL OR public.is_hr_admin());
DROP POLICY IF EXISTS read_announcements ON announcements;
CREATE POLICY read_announcements ON announcements FOR SELECT TO authenticated
USING (public.current_employee_id() IS NOT NULL OR public.is_hr_admin());

CREATE OR REPLACE VIEW directory_view WITH (security_invoker = false) AS
SELECT e.id, e.employee_code, e.first_name, e.last_name, e.work_email, e.phone,
       e.job_title, d.name AS department_name, e.location, e.role, e.status,
       e.hire_date, m.first_name || ' ' || m.last_name AS manager_name, e.manager_id
FROM public.employees e
LEFT JOIN public.departments d ON d.id = e.department_id
LEFT JOIN public.employees m ON m.id = e.manager_id
WHERE e.status <> 'terminated' AND public.current_employee_id() IS NOT NULL;
GRANT SELECT ON directory_view TO authenticated;

ALTER TABLE employment_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr_tickets ENABLE ROW LEVEL SECURITY;
ALTER TABLE expense_claims ENABLE ROW LEVEL SECURITY;
ALTER TABLE company_holidays ENABLE ROW LEVEL SECURITY;
ALTER TABLE shift_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE company_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE document_acknowledgments ENABLE ROW LEVEL SECURITY;
ALTER TABLE benefit_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE benefit_enrollments ENABLE ROW LEVEL SECURITY;
ALTER TABLE job_openings ENABLE ROW LEVEL SECURITY;
ALTER TABLE job_candidates ENABLE ROW LEVEL SECURITY;
ALTER TABLE candidate_interviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE onboarding_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE offboarding_cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE performance_goals ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning_courses ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE recognitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulse_surveys ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulse_responses ENABLE ROW LEVEL SECURITY;
ALTER TABLE succession_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE audit_events ENABLE ROW LEVEL SECURITY;

-- These core tables predate this migration; make sure inherited grants cannot
-- bypass RLS through table-level operations such as TRUNCATE.
REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLE employees, employee_compensation, attendance_logs,
    leave_balances, leave_requests, payslips, employee_documents, announcements, departments
    FROM anon, authenticated, PUBLIC;

GRANT USAGE ON TYPE hr_ticket_status, expense_status, candidate_stage, checklist_status, goal_status, course_status TO authenticated;
REVOKE ALL ON TABLE employment_history, hr_tickets, expense_claims, company_holidays, shift_assignments,
    company_documents, document_acknowledgments, benefit_plans, benefit_enrollments, job_openings,
    job_candidates, candidate_interviews, onboarding_tasks, offboarding_cases, performance_goals, learning_courses,
    learning_progress, recognitions, pulse_surveys, pulse_responses, succession_plans FROM anon, PUBLIC;
REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLE employment_history, hr_tickets, expense_claims, company_holidays, shift_assignments,
    company_documents, document_acknowledgments, benefit_plans, benefit_enrollments, job_openings,
    job_candidates, candidate_interviews, onboarding_tasks, offboarding_cases, performance_goals, learning_courses,
    learning_progress, recognitions, pulse_surveys, pulse_responses, succession_plans FROM authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE employment_history, hr_tickets, expense_claims, company_holidays, shift_assignments,
    company_documents, document_acknowledgments, benefit_plans, benefit_enrollments, job_openings,
    job_candidates, candidate_interviews, onboarding_tasks, offboarding_cases, performance_goals, learning_courses,
    learning_progress, recognitions, pulse_surveys, pulse_responses, succession_plans TO authenticated;
GRANT SELECT ON TABLE audit_events TO authenticated;

DROP POLICY IF EXISTS employment_history_read ON employment_history;
CREATE POLICY employment_history_read ON employment_history FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
DROP POLICY IF EXISTS employment_history_hr_write ON employment_history;
CREATE POLICY employment_history_hr_write ON employment_history FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

DROP POLICY IF EXISTS tickets_read_scope ON hr_tickets;
CREATE POLICY tickets_read_scope ON hr_tickets FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_hr_admin());
DROP POLICY IF EXISTS tickets_create_self ON hr_tickets;
CREATE POLICY tickets_create_self ON hr_tickets FOR INSERT TO authenticated
WITH CHECK (employee_id = current_employee_id());
DROP POLICY IF EXISTS tickets_update_hr ON hr_tickets;
CREATE POLICY tickets_update_hr ON hr_tickets FOR UPDATE TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

DROP POLICY IF EXISTS expense_read_scope ON expense_claims;
CREATE POLICY expense_read_scope ON expense_claims FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
DROP POLICY IF EXISTS expense_create_self ON expense_claims;
CREATE POLICY expense_create_self ON expense_claims FOR INSERT TO authenticated
WITH CHECK (employee_id = current_employee_id());
DROP POLICY IF EXISTS expense_review_manager_hr ON expense_claims;
CREATE POLICY expense_review_manager_hr ON expense_claims FOR UPDATE TO authenticated
USING (is_manager_of(employee_id) OR is_hr_admin())
WITH CHECK (is_manager_of(employee_id) OR is_hr_admin());

DROP POLICY IF EXISTS holidays_read ON company_holidays;
CREATE POLICY holidays_read ON company_holidays FOR SELECT TO authenticated USING (public.current_employee_id() IS NOT NULL OR public.is_hr_admin());
DROP POLICY IF EXISTS holidays_hr_write ON company_holidays;
CREATE POLICY holidays_hr_write ON company_holidays FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

DROP POLICY IF EXISTS shifts_read_scope ON shift_assignments;
CREATE POLICY shifts_read_scope ON shift_assignments FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
DROP POLICY IF EXISTS shifts_hr_write ON shift_assignments;
CREATE POLICY shifts_hr_write ON shift_assignments FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

DROP POLICY IF EXISTS company_documents_read ON company_documents;
CREATE POLICY company_documents_read ON company_documents FOR SELECT TO authenticated
USING (
    is_hr_admin()
    OR (published AND public.current_employee_id() IS NOT NULL
        AND (employee_id IS NULL OR employee_id = public.current_employee_id()))
);
DROP POLICY IF EXISTS company_documents_hr_write ON company_documents;
CREATE POLICY company_documents_hr_write ON company_documents FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());
DROP POLICY IF EXISTS document_ack_self_or_hr_read ON document_acknowledgments;
CREATE POLICY document_ack_self_or_hr_read ON document_acknowledgments FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_hr_admin());
DROP POLICY IF EXISTS document_ack_self_create ON document_acknowledgments;
CREATE POLICY document_ack_self_create ON document_acknowledgments FOR INSERT TO authenticated
WITH CHECK (employee_id = current_employee_id());

DROP POLICY IF EXISTS benefit_plans_read ON benefit_plans;
CREATE POLICY benefit_plans_read ON benefit_plans FOR SELECT TO authenticated USING ((active AND public.current_employee_id() IS NOT NULL) OR is_hr_admin());
DROP POLICY IF EXISTS benefit_plans_hr_write ON benefit_plans;
CREATE POLICY benefit_plans_hr_write ON benefit_plans FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());
DROP POLICY IF EXISTS benefit_enrollments_self_or_hr_read ON benefit_enrollments;
CREATE POLICY benefit_enrollments_self_or_hr_read ON benefit_enrollments FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_hr_admin());
DROP POLICY IF EXISTS benefit_enrollments_self_create ON benefit_enrollments;
CREATE POLICY benefit_enrollments_self_create ON benefit_enrollments FOR INSERT TO authenticated
WITH CHECK (employee_id = current_employee_id());
DROP POLICY IF EXISTS benefit_enrollments_hr_write ON benefit_enrollments;
CREATE POLICY benefit_enrollments_hr_write ON benefit_enrollments FOR UPDATE TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

CREATE OR REPLACE FUNCTION public.guard_benefit_enrollment()
RETURNS TRIGGER AS $$
DECLARE plan benefit_plans%ROWTYPE;
BEGIN
    SELECT * INTO plan FROM public.benefit_plans WHERE id = NEW.plan_id;
    IF plan.id IS NULL OR NOT plan.active THEN RAISE EXCEPTION 'This benefit plan is not open'; END IF;
    IF plan.enrollment_opens IS NOT NULL AND CURRENT_DATE < plan.enrollment_opens THEN RAISE EXCEPTION 'Enrollment has not opened'; END IF;
    IF plan.enrollment_closes IS NOT NULL AND CURRENT_DATE > plan.enrollment_closes THEN RAISE EXCEPTION 'Enrollment has closed'; END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_guard_benefit_enrollment ON benefit_enrollments;
CREATE TRIGGER trg_guard_benefit_enrollment BEFORE INSERT OR UPDATE ON benefit_enrollments
FOR EACH ROW EXECUTE FUNCTION public.guard_benefit_enrollment();

DROP POLICY IF EXISTS openings_read_scope ON job_openings;
CREATE POLICY openings_read_scope ON job_openings FOR SELECT TO authenticated
USING (public.current_employee_id() IS NOT NULL AND (status = 'open' OR hiring_manager_id = current_employee_id() OR is_hr_admin()));
DROP POLICY IF EXISTS openings_hr_write ON job_openings;
CREATE POLICY openings_hr_write ON job_openings FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());
DROP POLICY IF EXISTS candidates_read_scope ON job_candidates;
CREATE POLICY candidates_read_scope ON job_candidates FOR SELECT TO authenticated
USING (is_hr_admin() OR EXISTS (
    SELECT 1 FROM job_openings j
    WHERE j.id = job_candidates.opening_id AND j.hiring_manager_id = current_employee_id()
));
DROP POLICY IF EXISTS candidates_hr_write ON job_candidates;
CREATE POLICY candidates_hr_write ON job_candidates FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());
DROP POLICY IF EXISTS interviews_read_scope ON candidate_interviews;
CREATE POLICY interviews_read_scope ON candidate_interviews FOR SELECT TO authenticated
USING (is_hr_admin() OR EXISTS (
    SELECT 1 FROM job_candidates c JOIN job_openings j ON j.id = c.opening_id
    WHERE c.id = candidate_interviews.candidate_id AND j.hiring_manager_id = current_employee_id()
));
DROP POLICY IF EXISTS interviews_manage_scope ON candidate_interviews;
CREATE POLICY interviews_manage_scope ON candidate_interviews FOR ALL TO authenticated
USING (is_hr_admin() OR EXISTS (
    SELECT 1 FROM job_candidates c JOIN job_openings j ON j.id = c.opening_id
    WHERE c.id = candidate_interviews.candidate_id AND j.hiring_manager_id = current_employee_id()
)) WITH CHECK (is_hr_admin() OR EXISTS (
    SELECT 1 FROM job_candidates c JOIN job_openings j ON j.id = c.opening_id
    WHERE c.id = candidate_interviews.candidate_id AND j.hiring_manager_id = current_employee_id()
));

DROP POLICY IF EXISTS onboarding_read_scope ON onboarding_tasks;
CREATE POLICY onboarding_read_scope ON onboarding_tasks FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
DROP POLICY IF EXISTS onboarding_hr_write ON onboarding_tasks;
CREATE POLICY onboarding_hr_write ON onboarding_tasks FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());
DROP POLICY IF EXISTS onboarding_employee_complete ON onboarding_tasks;
CREATE POLICY onboarding_employee_complete ON onboarding_tasks FOR UPDATE TO authenticated
USING (employee_id = current_employee_id() AND owner_role = 'employee')
WITH CHECK (employee_id = current_employee_id() AND owner_role = 'employee');
DROP POLICY IF EXISTS onboarding_manager_complete ON onboarding_tasks;
CREATE POLICY onboarding_manager_complete ON onboarding_tasks FOR UPDATE TO authenticated
USING (owner_role = 'manager' AND is_manager_of(employee_id))
WITH CHECK (owner_role = 'manager' AND is_manager_of(employee_id));

DROP POLICY IF EXISTS offboarding_hr_only ON offboarding_cases;
CREATE POLICY offboarding_hr_only ON offboarding_cases FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

DROP POLICY IF EXISTS goals_read_scope ON performance_goals;
CREATE POLICY goals_read_scope ON performance_goals FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
DROP POLICY IF EXISTS goals_self_create ON performance_goals;
CREATE POLICY goals_self_create ON performance_goals FOR INSERT TO authenticated
WITH CHECK (employee_id = current_employee_id());
DROP POLICY IF EXISTS goals_manager_create ON performance_goals;
CREATE POLICY goals_manager_create ON performance_goals FOR INSERT TO authenticated
WITH CHECK (is_manager_of(employee_id));
DROP POLICY IF EXISTS goals_self_update ON performance_goals;
CREATE POLICY goals_self_update ON performance_goals FOR UPDATE TO authenticated
USING (employee_id = current_employee_id()) WITH CHECK (employee_id = current_employee_id());
DROP POLICY IF EXISTS goals_manager_update ON performance_goals;
CREATE POLICY goals_manager_update ON performance_goals FOR UPDATE TO authenticated
USING (is_manager_of(employee_id) OR is_hr_admin()) WITH CHECK (is_manager_of(employee_id) OR is_hr_admin());
DROP POLICY IF EXISTS goals_hr_create ON performance_goals;
CREATE POLICY goals_hr_create ON performance_goals FOR INSERT TO authenticated WITH CHECK (is_hr_admin());

DROP POLICY IF EXISTS courses_read ON learning_courses;
CREATE POLICY courses_read ON learning_courses FOR SELECT TO authenticated USING ((active AND public.current_employee_id() IS NOT NULL) OR is_hr_admin());
DROP POLICY IF EXISTS courses_hr_write ON learning_courses;
CREATE POLICY courses_hr_write ON learning_courses FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());
DROP POLICY IF EXISTS learning_progress_read_scope ON learning_progress;
CREATE POLICY learning_progress_read_scope ON learning_progress FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_manager_of(employee_id) OR is_hr_admin());
DROP POLICY IF EXISTS learning_progress_self_write ON learning_progress;
CREATE POLICY learning_progress_self_write ON learning_progress FOR ALL TO authenticated
USING (employee_id = current_employee_id()) WITH CHECK (employee_id = current_employee_id());
DROP POLICY IF EXISTS learning_progress_hr_write ON learning_progress;
CREATE POLICY learning_progress_hr_write ON learning_progress FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

DROP POLICY IF EXISTS recognitions_read ON recognitions;
CREATE POLICY recognitions_read ON recognitions FOR SELECT TO authenticated USING (public.current_employee_id() IS NOT NULL OR is_hr_admin());
DROP POLICY IF EXISTS recognitions_send_self ON recognitions;
CREATE POLICY recognitions_send_self ON recognitions FOR INSERT TO authenticated
WITH CHECK (from_employee_id = current_employee_id());

DROP POLICY IF EXISTS pulse_surveys_read ON pulse_surveys;
CREATE POLICY pulse_surveys_read ON pulse_surveys FOR SELECT TO authenticated USING ((active AND public.current_employee_id() IS NOT NULL) OR is_hr_admin());
DROP POLICY IF EXISTS pulse_surveys_hr_write ON pulse_surveys;
CREATE POLICY pulse_surveys_hr_write ON pulse_surveys FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());
DROP POLICY IF EXISTS pulse_responses_self_or_hr_read ON pulse_responses;
CREATE POLICY pulse_responses_self_or_hr_read ON pulse_responses FOR SELECT TO authenticated
USING (employee_id = current_employee_id() OR is_hr_admin());
DROP POLICY IF EXISTS pulse_responses_self_create ON pulse_responses;
CREATE POLICY pulse_responses_self_create ON pulse_responses FOR INSERT TO authenticated
WITH CHECK (employee_id = current_employee_id());

DROP POLICY IF EXISTS succession_hr_only ON succession_plans;
CREATE POLICY succession_hr_only ON succession_plans FOR ALL TO authenticated
USING (is_hr_admin()) WITH CHECK (is_hr_admin());

ALTER TABLE audit_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS audit_events_hr_read ON audit_events;
CREATE POLICY audit_events_hr_read ON audit_events FOR SELECT TO authenticated USING (is_hr_admin());

-- A small, non-sensitive event trail for workflow changes.
CREATE OR REPLACE FUNCTION public.log_hr_workflow_change()
RETURNS TRIGGER AS $$
DECLARE
    row_data JSONB;
    old_row JSONB;
    actor UUID;
    target_employee UUID;
    entity UUID;
    event_action TEXT;
BEGIN
    row_data := CASE WHEN TG_OP = 'DELETE' THEN NULL ELSE to_jsonb(NEW) END;
    old_row := CASE WHEN TG_OP = 'INSERT' THEN NULL ELSE to_jsonb(OLD) END;
    actor := public.current_employee_id();
    entity := COALESCE((row_data ->> 'id')::UUID, (old_row ->> 'id')::UUID);
    target_employee := COALESCE(NULLIF(row_data ->> 'employee_id', '')::UUID, NULLIF(old_row ->> 'employee_id', '')::UUID);
    IF TG_TABLE_NAME = 'employees' THEN target_employee := entity; END IF;
    event_action := TG_OP;
    INSERT INTO public.audit_events(actor_id, employee_id, entity_type, entity_id, action, details)
    VALUES (
        actor, target_employee, TG_TABLE_NAME, entity, event_action,
        jsonb_build_object(
            'old_status', old_row -> 'status', 'new_status', row_data -> 'status',
            'old_role', old_row -> 'role', 'new_role', row_data -> 'role',
            'old_stage', old_row -> 'stage', 'new_stage', row_data -> 'stage',
            'old_progress', old_row -> 'progress_percent', 'new_progress', row_data -> 'progress_percent',
            'old_settlement', old_row -> 'final_settlement_status', 'new_settlement', row_data -> 'final_settlement_status'
        )
    );
    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.guard_expense_reimbursement()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_hr_admin() THEN
        IF TG_OP = 'INSERT' THEN
            NEW.status := 'pending';
            NEW.reviewer_id := NULL;
            NEW.review_note := NULL;
            NEW.reviewed_at := NULL;
            NEW.reimbursed_at := NULL;
            RETURN NEW;
        END IF;
        IF OLD.status <> 'pending' THEN
            RAISE EXCEPTION 'Only pending claims can be reviewed';
        END IF;
        IF NEW.status NOT IN ('approved', 'declined') THEN
            RAISE EXCEPTION 'Managers can approve or decline claims; only HR can reimburse';
        END IF;
        NEW.employee_id := OLD.employee_id;
        NEW.category := OLD.category;
        NEW.merchant := OLD.merchant;
        NEW.spend_date := OLD.spend_date;
        NEW.amount := OLD.amount;
        NEW.currency := OLD.currency;
        NEW.description := OLD.description;
        NEW.receipt_path := OLD.receipt_path;
        NEW.reimbursed_at := OLD.reimbursed_at;
        NEW.created_at := OLD.created_at;
        NEW.reviewer_id := public.current_employee_id();
        NEW.reviewed_at := now();
        NEW.updated_at := now();
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_guard_expense_reimbursement ON expense_claims;
CREATE TRIGGER trg_guard_expense_reimbursement BEFORE INSERT OR UPDATE ON expense_claims
FOR EACH ROW EXECUTE FUNCTION public.guard_expense_reimbursement();

CREATE OR REPLACE FUNCTION public.guard_goal_feedback()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_hr_admin() THEN
        IF NOT public.is_manager_of(OLD.employee_id) THEN
            NEW.manager_feedback := OLD.manager_feedback;
        END IF;
        NEW.employee_id := OLD.employee_id;
        NEW.title := OLD.title;
        NEW.description := OLD.description;
        NEW.due_date := OLD.due_date;
        NEW.created_by := OLD.created_by;
        NEW.created_at := OLD.created_at;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_guard_goal_feedback ON performance_goals;
CREATE TRIGGER trg_guard_goal_feedback BEFORE UPDATE ON performance_goals
FOR EACH ROW EXECUTE FUNCTION public.guard_goal_feedback();

CREATE OR REPLACE FUNCTION public.guard_onboarding_task_update()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_hr_admin() THEN
        NEW.employee_id := OLD.employee_id;
        NEW.title := OLD.title;
        NEW.description := OLD.description;
        NEW.owner_role := OLD.owner_role;
        NEW.due_date := OLD.due_date;
        NEW.created_by := OLD.created_by;
        NEW.created_at := OLD.created_at;
        NEW.status := 'completed';
        NEW.completed_at := COALESCE(NEW.completed_at, now());
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_guard_onboarding_task_update ON onboarding_tasks;
CREATE TRIGGER trg_guard_onboarding_task_update BEFORE UPDATE ON onboarding_tasks
FOR EACH ROW EXECUTE FUNCTION public.guard_onboarding_task_update();

CREATE OR REPLACE FUNCTION public.guard_pulse_response()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.employee_id <> public.current_employee_id() THEN
        RAISE EXCEPTION 'Pulse responses can only be submitted for your own employee account';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.pulse_surveys s
        WHERE s.id = NEW.survey_id AND s.active
          AND (s.closes_at IS NULL OR s.closes_at >= now())
    ) THEN
        RAISE EXCEPTION 'This pulse survey is closed';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
DROP TRIGGER IF EXISTS trg_guard_pulse_response ON pulse_responses;
CREATE TRIGGER trg_guard_pulse_response BEFORE INSERT OR UPDATE ON pulse_responses
FOR EACH ROW EXECUTE FUNCTION public.guard_pulse_response();

DROP TRIGGER IF EXISTS audit_employee_changes ON employees;
CREATE TRIGGER audit_employee_changes AFTER INSERT OR UPDATE OR DELETE ON employees
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_ticket_changes ON hr_tickets;
CREATE TRIGGER audit_ticket_changes AFTER INSERT OR UPDATE OR DELETE ON hr_tickets
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_expense_changes ON expense_claims;
CREATE TRIGGER audit_expense_changes AFTER INSERT OR UPDATE OR DELETE ON expense_claims
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_candidate_changes ON job_candidates;
CREATE TRIGGER audit_candidate_changes AFTER INSERT OR UPDATE OR DELETE ON job_candidates
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_onboarding_changes ON onboarding_tasks;
CREATE TRIGGER audit_onboarding_changes AFTER INSERT OR UPDATE OR DELETE ON onboarding_tasks
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_offboarding_changes ON offboarding_cases;
CREATE TRIGGER audit_offboarding_changes AFTER INSERT OR UPDATE OR DELETE ON offboarding_cases
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_document_ack_changes ON document_acknowledgments;
CREATE TRIGGER audit_document_ack_changes AFTER INSERT OR UPDATE OR DELETE ON document_acknowledgments
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_succession_changes ON succession_plans;
CREATE TRIGGER audit_succession_changes AFTER INSERT OR UPDATE OR DELETE ON succession_plans
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_interview_changes ON candidate_interviews;
CREATE TRIGGER audit_interview_changes AFTER INSERT OR UPDATE OR DELETE ON candidate_interviews
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_leave_changes ON leave_requests;
CREATE TRIGGER audit_leave_changes AFTER INSERT OR UPDATE OR DELETE ON leave_requests
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_payslip_changes ON payslips;
CREATE TRIGGER audit_payslip_changes AFTER INSERT OR UPDATE OR DELETE ON payslips
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_employee_document_changes ON employee_documents;
CREATE TRIGGER audit_employee_document_changes AFTER INSERT OR UPDATE OR DELETE ON employee_documents
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_company_document_changes ON company_documents;
CREATE TRIGGER audit_company_document_changes AFTER INSERT OR UPDATE OR DELETE ON company_documents
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_benefit_enrollment_changes ON benefit_enrollments;
CREATE TRIGGER audit_benefit_enrollment_changes AFTER INSERT OR UPDATE OR DELETE ON benefit_enrollments
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_holiday_changes ON company_holidays;
CREATE TRIGGER audit_holiday_changes AFTER INSERT OR UPDATE OR DELETE ON company_holidays
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_shift_changes ON shift_assignments;
CREATE TRIGGER audit_shift_changes AFTER INSERT OR UPDATE OR DELETE ON shift_assignments
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_goal_changes ON performance_goals;
CREATE TRIGGER audit_goal_changes AFTER INSERT OR UPDATE OR DELETE ON performance_goals
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();
DROP TRIGGER IF EXISTS audit_learning_progress_changes ON learning_progress;
CREATE TRIGGER audit_learning_progress_changes AFTER INSERT OR UPDATE OR DELETE ON learning_progress
FOR EACH ROW EXECUTE FUNCTION public.log_hr_workflow_change();

-- Shared handbook/policy files use the existing private bucket and remain signed-URL only.
DROP POLICY IF EXISTS company_documents_storage_read ON storage.objects;
CREATE POLICY company_documents_storage_read ON storage.objects FOR SELECT TO authenticated
USING (
    bucket_id = 'hr-documents'
    AND EXISTS (
        SELECT 1 FROM public.company_documents d
        WHERE d.file_path = storage.objects.name AND d.published
          AND (d.employee_id IS NULL OR d.employee_id = public.current_employee_id())
    )
);
DROP POLICY IF EXISTS expense_receipts_manager_read ON storage.objects;
CREATE POLICY expense_receipts_manager_read ON storage.objects FOR SELECT TO authenticated
USING (
    bucket_id = 'hr-documents'
    AND EXISTS (
        SELECT 1 FROM public.expense_claims c
        WHERE c.receipt_path = storage.objects.name AND public.is_manager_of(c.employee_id)
    )
);
DROP POLICY IF EXISTS candidate_resume_manager_read ON storage.objects;
CREATE POLICY candidate_resume_manager_read ON storage.objects FOR SELECT TO authenticated
USING (
    bucket_id = 'hr-documents'
    AND EXISTS (
        SELECT 1 FROM public.job_candidates c
        JOIN public.job_openings j ON j.id = c.opening_id
        WHERE c.resume_path = storage.objects.name AND j.hiring_manager_id = public.current_employee_id()
    )
);

COMMIT;
