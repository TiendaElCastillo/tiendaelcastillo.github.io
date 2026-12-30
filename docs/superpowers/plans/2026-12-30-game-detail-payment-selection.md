# Game Detail Payment Selection Implementation Plan

> **For agentic workers:** Use native execution in this session; complete the tasks in order and verify each independently.

**Goal:** Make the game-detail payment selector feel unmistakably like Tienda El Castillo, with readable, accessible method cards on mobile and desktop.

**Architecture:** Preserve the existing HTML/CSS/JS SPA and dynamic method rendering. Add a small method-icon renderer for decorative SVG artwork, keep the existing method identifiers and selection handler unchanged, and scope the new presentation to the game-detail selector only.

**Tech Stack:** Static HTML, CSS, vanilla JavaScript, Node.js tests, GitHub Actions.

**Spec:** Project memory `Mejoras visuales por bloques - progreso.md`; skill references UI UX Pro Max, Impeccable polish/craft-floor/harden, Vercel Web Interface Guidelines.

## Global Constraints

- Keep CASTLE_MAINTENANCE_ENABLED=true.
- Keep method names, gamePaymentCatalog values, payment readiness, price lookups, aria-pressed, selectGamePaymentMethod, gamePaymentMethod, openGamePlanCheckout, product IDs and data attributes unchanged.
- Do not modify checkout, payment processing, orders, wallet, pricing, catalog data, Supabase, RPC or Edge Functions.
- Preserve the blue/white identity; use the existing crown-C SVG for Coronas.
- Keep touch targets at least 44px, visible focus, reduced-motion support and readable guidance.
- Increment storefront CSS URL and service-worker shell only once per block.

## Review Focus

- Transferencia CUP guidance is longer than the other methods and must wrap without overflow.
- Coronas icon must load from the existing relative SVG path and not introduce a network dependency.
- Disabled methods must still look disabled and remain non-selectable.
- Selected state must be clear without relying on color alone.
- At narrow mobile widths, the four methods must form a usable two-column layout without horizontal overflow.

---

### Task 1: Add failing tests

**Files:** Modify tests/checkout-reliability.test.cjs.

- [x] Assert the new method icon helper returns the expected decorative icon for each of the four exact method names.
- [x] Assert gamePaymentButton keeps method name, guidance, readiness/disabled state, aria-pressed, and the original selectGamePaymentMethod handler.
- [x] Assert scoped desktop/mobile layout, selected-state marker, focus-visible state, touch target and reduced-motion styles.
- [x] Assert storefront CSS v33 and shell-v250 references.
- [x] Run CI and confirm the new UI tests fail because the new presentation/helper is absent.

### Task 2: Implement the visual treatment

**Files:** Modify index.html, assets/storefront-polish.css and sw.js.

- [x] Add a small helper that returns four consistent, decorative SVG icons; use the existing assets/corona-coin.svg for Coronas.
- [x] Use the helper inside the existing method button while preserving every existing method value, text guidance, state attribute and click handler.
- [x] Add scoped premium method cards: four columns at desktop, two columns at mobile; strong selected state with checkmark; visible keyboard focus; clear disabled state; no hover-only interactions.
- [x] Keep motion subtle and disabled under prefers-reduced-motion.
- [x] Bump storefront-polish.css?v=33 and shell-v250.

### Task 3: Update cache expectations and verify

**Files:** Update only tests that explicitly pin the old cache or CSS version.

- [x] Update the required shell-v249 and storefront v32 assertions.
- [x] Run full workflow .github/workflows/checkout-reliability.yml.
- [x] Verify all Node tests, inline script syntax checks and PostgreSQL 17 integration.
- [x] Review final diff and confirm only presentational markup/CSS, asset references and test expectations changed.

### Task 4: Review, publish and record

- [x] Open a draft PR to main, read back the full diff, and perform a focused code review in this session.
- [x] After CI is fully green, integrate according to the owner's explicit main authorization.
- [x] Verify post-merge CI and GitHub Pages deploy.
- [x] Update project memory and tasks with merge SHA, workflow runs, limitations and next block.


## Completion record — 2026-12-30

- PR #184 merged into main as `174f8ac391a2fc27c9de984bf61fcfba5903fec1`.
- Pre-merge CI #1040 and post-merge CI #1041 both SUCCESS: 235/235 tests, 0 failures; PostgreSQL 17 integration SUCCESS.
- GitHub Pages run #391 SUCCESS (build, report, deploy).
- Verified main uses `storefront-polish.css?v=33`, `shell-v250`, and includes the existing `corona-coin.svg` in the app shell.
- No checkout/payment/business logic, prices, catalog data or Supabase production changes.
- Limitation: no connected Browser tab was available for a post-merge screenshot of the game-detail selector; source, diff, contrast and automation were reviewed instead.
