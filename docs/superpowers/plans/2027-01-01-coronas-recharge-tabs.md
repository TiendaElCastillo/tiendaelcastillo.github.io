# Corona Recharge Tabs Implementation Plan

> **For agentic workers:** Use native execution in this session; track each step as a checkbox.

**Goal:** Make the first Coronas recharge step visually structured like the game payment selector, with accessible payment-method and CUP-submethod tabs.

**Architecture:** Refine the existing static HTML/JS wallet dialog in place. Reuse game-payment SVG icons and current dynamic wallet settings; implement tab semantics and presentation without changing deposit submission, Supabase RPCs, bonus logic, or review rules.

**Tech Stack:** Static HTML, CSS, vanilla JavaScript, Node.js built-in test runner, GitHub Actions.

**Spec:** docs/superpowers/specs/2027-01-01-coronas-recharge-tabs-design.md

## Global Constraints
- Keep the existing 3-step dialog and one wizard instance.
- Available methods are still derived by walletDepositAvailableMethods(); CUP submethods by walletDepositSubmethodOptions().
- Rate, amount, minimum and credited preview remain dynamic from wallet_settings.
- Mandatory proof, existing field requirements, pending lock, snapshots, one-time 3% bonus and manual review are unchanged.
- Automatic accreditation stays conditional on a signed, exact, unique event for Transfermóvil and ETECSA/Saldo móvil only.
- EnZona, MiTransfer, iPhone/Banca Remota and USDT remain manual; don't enable a method.
- No live payments, deposits, wallet credits, orders or Central One dispatches.
- Preserve existing brand and vanilla HTML/CSS/JS stack.

## Review Focus
- A pending/incomplete deposit remains locked and uneditable.
- Switching methods resets only fields the current flow resets and preserves dynamic rates/configuration.
- Switching CUP submethods updates required sender/reference fields without changing validators.
- Invalid/unconfigured destinations do not appear as selectable tabs.
- Keyboard tab changes update selected state and panel labelling without leaving hidden tabs focusable.

---

### Task 1: Accessible method and submethod tabs
**Files:** `index.html`; Test: `tests/wallet-dialog-ui.test.cjs`
- [ ] Confirm RED for tablists, panels, aria-selected, IDs and keyboard handlers.
- [ ] Implement tab id helpers, dynamic tab rendering using currently available methods, and ArrowLeft/ArrowRight/Home/End handlers.
- [ ] Preserve existing update/reset functions and validations.
- [ ] Run targeted wallet dialog tests.

### Task 2: First-step hierarchy and rate summary
**Files:** `index.html`, `assets/storefront-polish.css`; Test: `tests/wallet-dialog-ui.test.cjs`
- [ ] Add clear headings for method/application selection and amount entry.
- [ ] Separate dynamic exchange rate, minimum amount and processing note.
- [ ] Reuse game payment SVG icons; no external imagery.
- [ ] Make payment tabs 3-column and CUP application tabs 2-column on mobile, with focus and reduced-motion states.
- [ ] Simplify the amount preview while retaining base Coronas, minimum and one-time 3% bonus.
- [ ] Run targeted tests and inline-script syntax checks.

### Task 3: Regression and delivery
**Files:** `sw.js`, `index.html` stylesheet query, cache-dependent tests; Obsidian notes after deploy.
- [ ] Increment PWA shell to v266 and storefront CSS query to v39.
- [ ] Update prior cache expectations.
- [ ] Run the complete checkout reliability test list and PostgreSQL 17 integration job.
- [ ] Review the complete diff for unintended payment/backend changes.
- [ ] Merge after successful checks (owner authorization already given).
- [ ] Verify post-merge CI and Pages deployment against the final main SHA.
- [ ] Update Obsidian with changes, tests, merge SHA, deploy, and any remaining visual QA limitation.
