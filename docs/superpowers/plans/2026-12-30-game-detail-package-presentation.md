# Game Detail Package Presentation Implementation Plan

> **For agentic workers:** Use native execution in this session; complete the tasks in order and verify each independently. Steps use checkbox syntax for tracking.

**Goal:** Improve the presentation and navigation clarity of package families, categories, package cards and prices inside the game-detail view without changing the catalog or purchase behavior.

**Architecture:** Keep the existing static HTML/CSS/JavaScript SPA and all five game-specific renderers. Add one scoped visual layer to `assets/storefront-polish.css`, preserving every existing category class, selected state, price lookup, product ID and checkout handler. Increment the CSS asset reference and PWA shell once.

**Tech Stack:** Static HTML, CSS, vanilla JavaScript, Node.js tests, GitHub Actions, Playwright + Chromium visual audit.

**Spec:** Project memory `Tienda El Castillo/01 Estado del proyecto/Mejoras visuales por bloques - progreso.md`, next block after #184/#185; visual plan in Obsidian.

## Global Constraints

- Keep `CASTLE_MAINTENANCE_ENABLED=true`.
- Do not edit catalog data, product IDs, category membership, order, prices, currency conversion, player validation, payment configuration/availability, payment reconciliation logic, checkout behavior, orders, wallet or backend. Visual copy and presentation of payment choices may change only when it describes the existing behavior accurately.
- Keep all existing category labels, counts, tabs, selected category state, roles, `aria-selected`, handlers, `data-buy-product` and `data-payment-method`.
- Preserve the official brand: blue/navy structure, white surfaces, violet from the castle icon as a deliberate secondary accent, and gold reserved for the crown/Coronas. Keep game-specific artwork and identity.
- Keep controls keyboard-visible, touch targets at least 44px, copy/prices readable, no hover-only affordances and reduced-motion support.
- Scope all new rules to `#store #gamesView #gameDetailPanel #gameDetailPlans`; do not affect admin, checkout, other catalogs or product data.
- Do not write to Supabase production or create real orders/payments.

## Task 1 — Test first

**Files:** `tests/checkout-reliability.test.cjs`.

- [x] Add assertions for all five game category tab families, shared selected/focus states, readable numeric prices, package CTA touch targets, responsive behavior and reduced motion.
- [x] Run CI and confirm the new test fails specifically because the Block 4 visual rules do not yet exist; then implement and verify the full test set for the Block 4 rules.

## Task 2 — Visual implementation

**Files:** `assets/storefront-polish.css`.

- [x] Unify category tab hierarchy and count badges across Free Fire, Mobile Legends, Blood Strike, PUBG Mobile and Arena Breakout.
- [x] Make active category unmistakable without relying on color alone; preserve existing labels/counts and ARIA state.
- [x] Improve catalog headings, subcategory headings, package-card consistency, price emphasis and button sizing while retaining game-specific artwork.
- [x] Keep the rules responsive, keyboard accessible and motion-sensitive; do not edit the renderers or purchase logic.

## Task 3 — Asset cache and regression verification

**Files:** `index.html`, `sw.js`, and only tests pinning the old CSS/cache versions.

- [x] Bump `storefront-polish.css?v=33` to `v=34` and PWA `shell-v250` to `shell-v251` exactly once.
- [x] Update cache-version expectations in the relevant tests.
- [x] Run the checkout-reliability Node suite, inline JavaScript syntax checks and PostgreSQL 17 integration; see CI #1069 / `52777698353`.
- [x] Inspect Playwright/Chromium screenshots with synthetic fixtures and blocked network mutations; final audit #13 / `52783677540`: 174 captures across 1365×900, 390×844 and 360×800.

## Task 4 — Review and record

- [x] Review the complete PR diff, verify only scoped CSS/markup presentation, explanatory copy, asset versions and tests changed; no payment configuration or reconciliation logic is changed.
- [x] Integrate PR #186 into `main`: merge commit `060fbde9f0c59f3672d0b04843b6603e6bc00c54`.
- [x] Verify post-merge CI #1084 / `52784324230` and GitHub Pages #393 / `52784321675`: both SUCCESS, including PostgreSQL 17 and deployment.
- [x] Update Obsidian progress/task notes with exact merge SHA, workflow evidence, visual audit and safety evidence.


## Bloque 5 — selector de métodos de pago e identidad violeta

**Alcance añadido a esta misma PR:** mejorar la presentación de `¿Cómo quieres pagar?` en la ficha de juego y el selector de submétodos CUP del checkout.

- [x] Cambiar las tarjetas a una estructura legible: icono, nombre, estado visible y explicación breve; escritorio en dos columnas y móvil en una columna.
- [x] Añadir el violeta oficial del icono/castillo como acento de recomendación y selección; azul sigue siendo la base, verde se reserva para automático, neutro para aprobación manual y oro para Coronas.
- [x] Saldo móvil: estado «Automático en pocos segundos» y explicación de que se comprueba al llegar el SMS ETECSA y coincidir el importe exacto y el móvil remitente.
- [x] Transferencia CUP: destacar Transfermóvil como recomendado y automático en pocos segundos; explicar que EnZona, MiTransfer e iPhone requieren «Aprobación manual · menos de 10 minutos» cuando estén habilitados.
- [x] En el selector CUP, añadir badges semánticos para automático/manual y una marca «Recomendado» en Transfermóvil. Los submétodos que no estén configurados permanecen deshabilitados y no se anuncian como disponibles.
- [x] Mantener las verificaciones de seguridad: Transfermóvil exige coincidencia exacta de tarjeta BANDEC receptora, importe, N.º de Transacción y móvil remitente; ETECSA exige importe exacto y móvil remitente. La captura no sustituye el aviso de pago real.
- [x] Mantener funciones y operaciones: `isPaymentMethodReady`, `isTransferCupSubmethodReady`, handlers, campos obligatorios, selección del método, checkout, conciliación, estado del pedido, wallet y backend sin cambios.
- [x] Separar la guía corta compartida de la explicación ampliada del selector, para no inflar las tarjetas de producto ni el resumen de checkout.
- [x] Añadir pruebas de regresión de textos, recomendación, estados y CSS responsive/accesible.

### Verificación acumulada del bloque 5

- HEAD candidato durante la última ejecución: `8e324da46b70efb3da9f5dc85df77c48665edae7`; los commits posteriores actualizaron únicamente expectativas de pruebas y la jerarquía de color.
- Workflow #1069 / `52777698353`: job de tienda SUCCESS; **237/237 tests PASS**, 0 fallos; cuatro scripts inline con sintaxis válida.
- Integración PostgreSQL 17 del workflow #1069 estaba todavía en ejecución al actualizar esta nota; completar lectura del resultado antes de cerrar CI.
- El acceso a la pestaña Browser conectada no estuvo disponible en la sesión; la inspección visual de capturas reales del candidato (390 px, móvil estrecho y escritorio) sigue abierta. No declarar esta puerta pasada.
- PR #186 permanece OPEN y sin merge. No se ha desplegado este rediseño en GitHub Pages ni se ha tocado Supabase producción.


## Cierre final — producción (30-12-2026)

- PR #186 merged en `main`: `060fbde9f0c59f3672d0b04843b6603e6bc00c54`.
- HEAD de código probado antes del merge: `17919bd78efe479c7f2f9d89bc4ce0b01aae60cd`.
- CI previo al merge #1083 / `52783836791`: SUCCESS; 237/237 Node tests PASS, mantenimiento y 4 scripts inline con sintaxis válida, PostgreSQL 17 SUCCESS.
- CI post-merge #1084 / `52784324230`: SUCCESS; ambos jobs SUCCESS y PostgreSQL 17 SUCCESS.
- GitHub Pages #393 / `52784321675`: build y deploy SUCCESS.
- Modo mantenimiento sigue activo; `storefront-polish.css?v=34`, `shell-v251`.
- Auditoría visual final #13 / `52783677540`: SUCCESS, 174 capturas/vistas, ANTES y DESPUÉS en 1365×900, 390×844 y 360×800.
- Los cuatro logotipos CUP y la corona de Coronas cargan en todos los viewports candidatos, cada SVG CUP con naturalWidth=150.
- El badge compacto «Transfermóvil recomendado» cabe sin overflow: 186/186 px desktop, 167/167 px en 390 y 360 px.
- Los cuatro submétodos y sus estados se inspeccionaron en los seis recorridos; se capturaron también estados seleccionados.
- Seguridad: 6 pedidos ficticios, todos payment_review; Supabase real no contactado; 0 escrituras no simuladas; 0 despacho/contacto Central One; 0 mutaciones externas.
- No hubo cambios a configuración/lógica de pagos, validación, precios, checkout, pedidos, wallet, Supabase, RPC ni Edge Functions.
- La publicación no abrió la tienda al público: maintenance sigue activo.
