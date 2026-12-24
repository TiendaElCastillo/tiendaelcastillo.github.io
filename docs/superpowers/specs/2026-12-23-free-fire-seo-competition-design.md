# Free Fire SEO competition — design

## Intent
Increase qualified organic visits from people in Cuba searching how to recharge Free Fire diamonds. Make Tienda El Castillo a credible result immediately below or ahead of Next Level over time.

## Current evidence
- Search Console Cuba (2026-09-21 to 2026-12-21): 9 query/page/device rows. The phrase “recargar diamantes free fire por id en cuba” produced 2 clicks and 6 impressions at average position 4.2, but Google attributed them to the legacy `/tienda-el-castillo/recargas-juegos-cuba.html` path. “como recargar diamantes en free fire desde cuba android” produced 2 clicks and 6 impressions at average position 10.3, also on that legacy path.
- The current dedicated page `/recargar-free-fire-cuba.html` is not yet recognized by Google in the latest URL inspection.
- Sampled Google mobile SERPs in the United States with Spanish language show Next Level’s dedicated Free Fire page at #1 for three related queries; Tienda El Castillo’s general hub appears at #9 for one query and the dedicated page does not appear in the top 10. These SERPs are a proxy, not Cuba rankings.
- Next Level has both a transactional Free Fire page and an informational Cuba guide, linked from a guide hub, payments guide, references/About and game pages.
- Tienda El Castillo’s business rules require the catalog and prices to remain hidden until login. External payments are reviewed before authorization. Free Fire service is verified for LATAM only.

## Goals
- Make the existing dedicated Free Fire page the clearest response to “cómo recargar diamantes de Free Fire desde Cuba por ID”.
- Explain the actual journey from login to successful request, ID/name/region checks, payment review, delivery timing, order tracking and support.
- Strengthen relevant contextual links from the hub, payment guide, order status guide and About page.
- Keep Google’s canonical URL as `https://tiendaelcastillo.github.io/recargar-free-fire-cuba.html`.

## Non-goals
- Do not copy Next Level text, page structure word-for-word, visuals, prices, public package tables or testimonials.
- Do not publish prices/packages or expose checkout controls before login.
- Do not invent reviews, star ratings, delivery statistics, discounts, regions or automatic payment claims.
- Do not add guide/tutorial blocks to the homepage.
- Do not change auth, checkout, payments, orders, Coronas, balances, Supabase, RLS or provider integrations.

## Approach
Improve the existing Free Fire page and four relevant internal-link anchors. Do not create a near-duplicate Free Fire landing page. The page already has a canonical, one H1, FAQ schema, BreadcrumbList, Garena ID help reference and delivery conditions. Preserve these and add concise, original sections about the customer-verifiable checks and what to do when a request is pending.

## Proposed page content
- Title: “Cómo recargar diamantes de Free Fire desde Cuba por ID | Tienda El Castillo”.
- Meta description: “Guía para recargar diamantes Free Fire desde Cuba por UID. Solo región LATAM, nombre validado, pagos revisados y seguimiento del pedido. Sin contraseña.”
- Keep H1 aligned to the title.
- Add a “Qué se comprueba antes de autorizar la recarga” section explaining: the entered UID, displayed player name and LATAM region are checked; external payment evidence is associated with the order but does not itself mean the payment is confirmed; the order can be followed using its visible status and folio.
- Add clear guidance to avoid a duplicate payment/order and link to the order-status guide and payment guide.
- Keep the existing less-than-10 / up-to-30-minute promise and its start condition.

## Constraints
- Production is protected by branch + PR + CI. Use a clean branch from current main.
- Tests must pin title, H1, required trust content, no public prices and internal anchor text.
- Only change five public HTML pages, sitemap if their dateModified values need adjustment, llms.txt if its page summary changes, SW cache, and SEO tests.
