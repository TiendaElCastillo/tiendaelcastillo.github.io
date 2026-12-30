# Game Detail Package Presentation Implementation Plan

> **For agentic workers:** Use native execution in this session; complete the tasks in order and verify each independently. Steps use checkbox syntax for tracking.

**Goal:** Improve the presentation and navigation clarity of package families, categories, package cards and prices inside the game-detail view without changing the catalog or purchase behavior.

**Architecture:** Keep the existing static HTML/CSS/JavaScript SPA and all five game-specific renderers. Add one scoped visual layer to `assets/storefront-polish.css`, preserving every existing category class, selected state, price lookup, product ID and checkout handler. Increment the CSS asset reference and PWA shell once.

**Tech Stack:** Static HTML, CSS, vanilla JavaScript, Node.js tests, GitHub Actions, Playwright + Chromium visual audit.

**Spec:** Project memory `Tienda El Castillo/01 Estado del proyecto/Mejoras visuales por bloques - progreso.md`, next block after #184/#185; visual plan in Obsidian.

## Global Constraints

- Keep `CASTLE_MAINTENANCE_ENABLED=true`.
- Do not edit catalog data, product IDs, category membership, order, prices, currency conversion, player validation, payment methods, checkout, orders, wallet or backend.
- Keep all existing category labels, counts, tabs, selected category state, roles, `aria-selected`, handlers, `data-buy-product` and `data-payment-method`.
- Preserve the blue/white brand, navy selected treatment and restrained gold accent already used in the payment selector; keep game-specific artwork and identity.
- Keep controls keyboard-visible, touch targets at least 44px, copy/prices readable, no hover-only affordances and reduced-motion support.
- Scope all new rules to `#store #gamesView #gameDetailPanel #gameDetailPlans`; do not affect admin, checkout, other catalogs or product data.
- Do not write to Supabase production or create real orders/payments.

## Task 1 — Test first

**Files:** `tests/checkout-reliability.test.cjs`.

- [ ] Add assertions for all five game category tab families, shared selected/focus states, readable numeric prices, package CTA touch targets, responsive behavior and reduced motion.
- [ ] Run CI and confirm the new test fails specifically because the Block 4 visual rules do not yet exist.

## Task 2 — Visual implementation

**Files:** `assets/storefront-polish.css`.

- [ ] Unify category tab hierarchy and count badges across Free Fire, Mobile Legends, Blood Strike, PUBG Mobile and Arena Breakout.
- [ ] Make active category unmistakable without relying on color alone; preserve existing labels/counts and ARIA state.
- [ ] Improve catalog headings, subcategory headings, package-card consistency, price emphasis and button sizing while retaining game-specific artwork.
- [ ] Keep the rules responsive, keyboard accessible and motion-sensitive; do not edit the renderers or purchase logic.

## Task 3 — Asset cache and regression verification

**Files:** `index.html`, `sw.js`, and only tests pinning the old CSS/cache versions.

- [ ] Bump `storefront-polish.css?v=33` to `v=34` and PWA `shell-v250` to `shell-v251` exactly once.
- [ ] Update cache-version expectations in the relevant tests.
- [ ] Run the full checkout-reliability workflow, inline JavaScript syntax checks, PostgreSQL 17 integration and the visual audit.
- [ ] Inspect the new Playwright/Chromium screenshots for real game-detail states where safe, using synthetic fixtures and with network mutations blocked.

## Task 4 — Review and record

- [ ] Review the complete PR diff, verify only scoped CSS, asset versions and tests changed.
- [ ] Integrate only after all required CI and visual checks succeed under the existing main-branch authorization.
- [ ] Verify post-merge CI and GitHub Pages; update Obsidian state, plan, task list and index with exact SHAs, workflow evidence and any capture limitations.
