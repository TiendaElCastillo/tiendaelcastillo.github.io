# Payment Operations Controls Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep all changes on `feature/payment-operations-controls-20261227`; do not deploy to production until CI, SQL integration tests, and code review pass.

**Goal:** Give the store administrator a safe private view of payment-notification events and a server-enforced emergency pause for new Central One dispatches.

**Architecture:** Add a private singleton dispatch-control row and service-role-only SECURITY DEFINER RPCs. Extend the existing authenticated Edge Functions to expose the control and bounded payment-event history to admins. Enforce the pause before event/ wallet claims and again immediately before any POST to Central One `/orders`; keep provider status refreshes available while paused. Render admin-only controls inside the existing Payments panel.

**Tech Stack:** PostgreSQL 17 / Supabase SQL migrations, Deno Edge Functions, vanilla JavaScript, Node test runner.

**Spec:** Existing approved project plan: `Tienda El Castillo/01 Estado del proyecto/Plan de mejora visual y validación de pagos antes de pruebas - 27-12-2026.md`.

## Global Constraints

- Production store maintenance remains enabled; no customer money or live Central One balance may be used for testing.
- A pause blocks new outbound order submissions, not status refreshes of orders already submitted.
- In-flight requests that passed the last server-side pause check may still finish; the UI must explain this.
- All privileged event and dispatch-control RPCs require service_role; admin mutations also verify `profiles.role = 'admin'`.
- Never expose raw SMS bodies, tokens, signing material, private keys, or complete unmasked customer banking data in the UI.
- Preserve ETECSA / Transfermóvil automatic reconciliation rules and existing EnZona / MiTransfer / iPhone restrictions.
- Default dispatch state on migration is unpaused to preserve current behavior; the owner can pause explicitly from Admin > Pagos.
- Changes remain on a feature branch until verified; no automatic merge/deploy.

## Review Focus

- Pause must block scheduled queues, direct admin submissions, and customer wallet submissions.
- A pause activated after claim but before provider POST must return the order to a retryable state without refunding or charging again.
- A database/control read failure must fail closed before a provider order is sent.
- Status refresh for existing provider orders must continue while paused.
- Event history must be admin-only, bounded, sanitized, and never expose raw SMS payloads.
- Unpausing must require the admin action and retain an audit trail of the latest actor, time and pause reason.

---

### Task 1: Database dispatch control and ETECSA event-list RPC

**Files:**
- Create: `supabase/migrations/20261227210000_payment_operations_controls.sql`
- Test: `tests/payment-operations-controls.integration.sh`
- Test: `tests/payment-operations-controls.test.cjs`

**Interfaces:**
- Produces `public.central_one_dispatch_control_get(p_admin_id uuid)`, `public.central_one_dispatch_control_set(p_admin_id uuid,p_paused boolean,p_reason text)`, and `public.ete_cubacel_list_events(p_admin_id uuid)`.
- All functions are executable by service_role only; the functions validate the administrator identity where required.
- `get` accepts a NULL admin ID for trusted scheduled server dispatch checks; it remains inaccessible except to service_role.

- [ ] Add failing static and PostgreSQL integration tests for migration objects, admin checks, grants and safe ETE event output.
- [ ] Run tests and confirm they fail because the migration/RPCs do not exist.
- [ ] Add private singleton table with RLS enabled and no direct Data API grants; preserve current state by inserting `paused=false`.
- [ ] Add get/set RPCs using empty search_path, fully qualified names, service_role check and admin-role verification for the set operation.
- [ ] Add bounded latest-100 ETECSA event listing with masked sender phone and order summary; never return notification body.
- [ ] Run PostgreSQL integration test and static test; verify ACLs and role behavior.

### Task 2: Edge API and Central One dispatch guard

**Files:**
- Modify: `supabase/functions/ete-cubacel-api/index.ts`
- Modify: `supabase/functions/central-one-order/index.ts`
- Test: `tests/payment-operations-controls.test.cjs`

**Interfaces:**
- `ete-cubacel-api` action `list_payment_events` returns `ete_events` and `transfer_events` only after `adminContext`.
- `central-one-order` actions `dispatch_control_get` and `dispatch_control_set` are admin-authenticated.
- Internal helper reads `central_one_dispatch_control_get(NULL)` using service_role.
- Pause is checked before any claim and immediately before the outbound provider `/orders` POST.

- [ ] Add failing tests for the two admin APIs and for all dispatch entry paths.
- [ ] Add event-list API route using the ETECSA list RPC and existing Transfermóvil list RPC.
- [ ] Add admin get/set APIs for the global dispatch control.
- [ ] Gate wallet, ETECSA and Transfermóvil background dispatch queues when paused, while continuing provider status refresh.
- [ ] Gate explicit admin and wallet submissions before claim; fail closed if control cannot be read.
- [ ] Re-check immediately before provider POST; if pause became active after claim, persist `retryable` and preserve the same idempotency key without refunding.
- [ ] Run Deno type checks and static tests.

### Task 3: Admin-only operations panel

**Files:**
- Modify: `assets/admin-panel.js`
- Modify: `index.html`
- Modify: `sw.js`
- Test: `tests/payment-operations-controls.test.cjs`

- [ ] Add failing tests for the operations panel, pause/resume copy, event list and asset cache versions.
- [ ] Add a panel under Admin > Pagos with paused/running state, pause reason, latest admin/time, and refresh.
- [ ] Require a reason to pause and confirmation to resume.
- [ ] Explain that no new requests start after the pause check, but an already in-flight request may finish.
- [ ] Render recent ETECSA and Transfermóvil events via textContent only, with amount, method, masked sender, transaction reference when applicable, timestamp, match/status and linked order summary.
- [ ] Never render raw SMS text or private signing details.
- [ ] Bump admin-panel.js cache query and PWA shell version consistently.
- [ ] Run Node tests and syntax checks.

### Task 4: Integration review and release preparation

- [ ] Run all existing store/SEO/payment/Android tests plus the new SQL integration test.
- [ ] Run Deno type checks for `ete-cubacel-api` and `central-one-order`.
- [ ] Review the entire branch diff for dispatch bypasses, access control, data minimization, and pause semantics.
- [ ] Open a PR against main and wait for all applicable checks.
- [ ] Only after verified CI and review, apply the exact migration and deploy the matching Edge Functions to production.
- [ ] Keep maintenance enabled; do not pair the phone or trigger real dispatch from this implementation task.
- [ ] Record the post-deploy versions and perform read-only verification that the default control is unpaused and existing data/cron are unchanged.
- [ ] Schedule the physical Redmi Note 13 pairing/offline/reconnect test as a separate controlled step with the owner.
