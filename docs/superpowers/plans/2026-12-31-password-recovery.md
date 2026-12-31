# Password Recovery Implementation Plan

> **For agentic workers:** Use this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** Deliver a dedicated, secure password-recovery experience inside the existing Tienda El Castillo SPA and prepare Gmail SMTP delivery through Supabase Auth.

**Architecture:** Keep Supabase Auth as the only identity system. Add separate request and reset views to the existing authentication panel; use the existing PASSWORD_RECOVERY event and updateUser flow. Configure SMTP and redirect settings only in the Supabase Dashboard, never in public source files.

**Tech Stack:** Static HTML/CSS/JavaScript, Supabase JS Auth, Node.js built-in test runner, GitHub Actions.

**Spec:** [2026-12-31-password-recovery-design.md](../specs/2026-12-31-password-recovery-design.md)

## Global Constraints
- Do not require Gmail confirmation during signup.
- Do not change CAPTCHA / silent signup anti-bot behavior.
- Do not store SMTP credentials or app passwords in GitHub.
- Do not reveal whether an entered email exists.
- Do not modify orders, payments, wallet, database tables, or provider functions.
- Keep the maintenance screen active.
- Do not claim SMTP works until a real test message is delivered.

## Review Focus
- Unknown email and known email must receive the same public response.
- Invalid email format must be rejected before submission.
- Repeated requests and SMTP rate limits must produce safe, user-readable feedback.
- Expired or already-used recovery links must not allow password changes.
- Recovery link opening must work in a fresh browser/PWA context on mobile as well as desktop.

---

### Task 1: Regression tests for dedicated recovery
**Files:**
- Create: tests/auth-recovery-flow.test.cjs
- Modify: .github/workflows/checkout-reliability.yml

**Interfaces:** Tests inspect the public SPA markup and recovery functions; no test account or live email is created.

- [ ] Add tests for a separate request view, separate recovery email field, neutral response, safe redirect, PASSWORD_RECOVERY view, minimum length, matching passwords, and updateUser.
- [ ] Run the tests in CI before implementing; they must fail against the existing integrated flow.
- [ ] Add the new test file to the workflow's Node test command.

### Task 2: Implement the two dedicated recovery views
**Files:**
- Modify: index.html
- Modify: sw.js

**Interfaces:** Keep the existing global showPasswordRecovery(), sendPasswordRecovery(), and saveRecoveredPassword() entry points used by markup, but make the request state use #recoveryEmail and a dedicated screen.

- [ ] Add separate request and reset-password containers and navigation back to login.
- [ ] Make the request handler validate and normalize the separate recovery email; call db.auth.resetPasswordForEmail with the store root redirect.
- [ ] Use the same neutral response regardless of account existence; do not render raw Auth errors.
- [ ] Make PASSWORD_RECOVERY switch to the reset view; validate length and confirmation before db.auth.updateUser.
- [ ] Handle successful password update when the recovery session is present and gracefully return to login if the session is no longer available.
- [ ] Preserve signup, login, referral metadata, analytics, and maintenance behavior.
- [ ] Bump the PWA shell cache version so existing installs fetch the corrected HTML.

### Task 3: Verify and prepare Gmail SMTP
**Files:**
- Create: docs/auth/password-recovery-gmail-smtp.md

**Interfaces:** No SMTP secret or owner email goes into the repository. Configuration is in Supabase Dashboard only.

- [ ] Document exact host/port/security fields, sender name, app-password handling, recovery template and authorized redirect URL.
- [ ] Verify the production project identity before changing its Auth settings.
- [ ] Configure the real Gmail sender and test delivery only when the owner supplies the correct sender address and creates the app password in Google.
- [ ] Confirm that signup email confirmation remains disabled.

### Task 4: Final verification and release
**Files:** Changed files above.

- [ ] Run the full existing Node reliability suite and inline-script syntax checker in GitHub Actions.
- [ ] Inspect the PR diff for unrelated changes and security leaks.
- [ ] Verify the deployed HTML and service-worker cache version after merge.
- [ ] Report separately: deployed UI, Supabase SMTP configuration, and actual delivery test.
