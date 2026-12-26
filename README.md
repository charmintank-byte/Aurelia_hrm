# Aurelia HRM

Aurelia is a role-aware HR workspace built as a single-page HTML app with Supabase authentication, PostgreSQL, Row-Level Security, and private Supabase Storage.

## Database setup

Run these SQL files in order in the Supabase SQL editor:

1. `01_schema_and_security.sql` — core tables, roles, RLS, and private document storage.
2. `02_seed_users.sql` — sample departments and sample employees. Replace the three auth UID placeholders first.
3. `03_hrm_expansion.sql` — employee services, expenses, scheduling, documents and acknowledgments, benefits, hiring, onboarding/offboarding tracking, goals, learning, recognition, pulse surveys, and audit events.

The new modules in `03_hrm_expansion.sql` are not available until that migration has been applied.

## Current modules

- Employee directory, role-aware profiles, and employment history
- HR can remove a user’s Aurelia access from the directory while retaining their employee record and HR history; the Supabase Auth account must be disabled separately
- Attendance, shift assignments, company holidays, leave, and payroll with PF/PT/TDS fields
- Employee HR tickets, expense claims and receipt uploads, and benefits enrollment
- Shared and employee-scoped document library, typed-name policy acknowledgments, and expiry tracking
- Hiring pipeline, interview schedules, onboarding checklists, offboarding, and succession plans
- Goals, learning progress, peer recognition, and pulse surveys
- Workforce insights and HR-only workflow audit events
- Supabase Auth TOTP MFA, required by the app at sign-in after a factor is verified
- Read-only demo mode with fictional sample data for exploring the workspace without signing in to a Supabase account

Recruiting emails, email/chat notifications, AI policy assistance, biometric or geofenced attendance, and SSO need external integrations. Interview schedules are stored in Aurelia but do not send calendar invitations. Offboarding unlinks the employee and removes Aurelia data access after HR finalizes the checklist; the Supabase Auth user still needs to be banned or deleted in the identity provider for full account deprovisioning.
