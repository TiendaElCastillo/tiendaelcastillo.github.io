# Free Fire SEO competition Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Improve organic relevance and trust for Free Fire recharge searches from Cuba without exposing protected commerce details.

**Architecture:** Strengthen the existing dedicated Free Fire guide and improve contextual internal links from four relevant pages. Keep canonical URL and existing structured data. No new duplicate page.

**Tech Stack:** Static HTML, JSON-LD, XML sitemap, service worker cache and Node.js built-in test runner.

**Spec:** `docs/superpowers/specs/2026-12-23-free-fire-seo-competition-design.md`

## Global Constraints
- Spanish (Cuba), precise game facts and LATAM-only Free Fire.
- Prices and packages remain visible only after login.
- No fabricated reviews, counts, guarantees or competitor claims.
- Homepage must not become a guide page.
- No changes to auth, checkout, payments, orders, Coronas, balances, Supabase, RLS or provider integrations.
- Work from a clean branch based on main, then PR and CI before merge.

## Review Focus
- Mobile display: new explanatory sections must remain readable on narrow screens.
- Duplicate content: strengthen the existing guide rather than creating a second Free Fire article.
- Payment misunderstanding: screenshots do not confirm payment; external payments need review.
- Region mismatch: stop before payment if the account is not LATAM.
- Legacy SEO: existing old paths must not be deleted or set noindex during this content task.

---

### Task 1: Pin the Free Fire search intent and trust information

**Files:**
- Modify: `tests/seo-cuba-pages.test.cjs`
- Test: same Node.js test file

- [ ] Add a test requiring the exact new title and H1.
- [ ] Add assertions for the ID/name/region review, payment association and review, duplicate-order caution, and support links.
- [ ] Assert no public CUP or USDT prices appear.
- [ ] Add a test requiring four contextual link anchors from hub, payment, order status and About pages.
- [ ] Run the SEO test file and confirm it fails only because the intended content/anchors are not present.

### Task 2: Strengthen the existing Free Fire page

**Files:**
- Modify: `recargar-free-fire-cuba.html`

- [ ] Update title, meta description, OG/Twitter title and description, and matching WebPage JSON-LD values.
- [ ] Keep exactly one H1 and the canonical URL.
- [ ] Add a concise section describing what is checked before authorization: UID, displayed name, LATAM region, payment review and order tracking.
- [ ] Add a clear pending-order instruction: preserve the folio, use support and do not make another payment or duplicate order.
- [ ] Preserve existing Android instructions, Garena help link, FAQPage, BreadcrumbList and delivery-time conditions.
- [ ] Keep packages/prices hidden until login.

### Task 3: Strengthen contextual internal links

**Files:**
- Modify: `recargas-juegos-cuba.html`
- Modify: `como-pagar-recargas-juegos-cuba.html`
- Modify: `consultar-estado-recarga-cuba.html`
- Modify: `sobre-tienda-el-castillo.html`

- [ ] Set relevant anchors to descriptive Spanish phrases that name Free Fire, Cuba, ID or the payment/tracking intent.
- [ ] Keep links pointing to the one existing canonical Free Fire guide.
- [ ] Do not add new guide blocks to the homepage.

### Task 4: Update discoverability metadata and mobile cache

**Files:**
- Modify: `sitemap.xml`
- Modify: `llms.txt` only if its page description needs alignment
- Modify: `sw.js`
- Modify: `tests/admin-orders-panel.test.cjs`
- Modify: `tests/checkout-reliability.test.cjs`
- Modify: `tests/direct-proof-staging.test.cjs`
- Modify: `tests/seo-cuba-pages.test.cjs`
- Modify: `tests/turnstile-mobile-performance.test.cjs`

- [ ] Keep the changed page’s lastmod accurate as 2026-12-23.
- [ ] Bump service-worker shell from v230 to v231.
- [ ] Update all existing test expectations from v230 to v231.
- [ ] Run the full repository CI suite and PostgreSQL 17 regression job.

## Verification
- Free Fire title/H1 and description aligned to the target query.
- One canonical and one H1.
- FAQPage and BreadcrumbList remain valid.
- No prices or packages appear publicly.
- Links resolve to the current guide.
- Sitemap includes the canonical URL and accurate lastmod.
- CI passes before merging.
