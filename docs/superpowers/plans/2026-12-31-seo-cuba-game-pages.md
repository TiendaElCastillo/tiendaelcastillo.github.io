# SEO competitivo de juegos en Cuba — plan de implementación

> Ejecutar en la rama `seo/competitive-optimization-20261231`, creada desde el main actual. No integrar en producción dentro de esta tarea.

**Objetivo:** aumentar la relevancia orgánica por juego, mejorar el enlazado interno visible y actualizar la información de pagos sin afirmaciones comerciales no verificadas.

**Especificación:** `docs/superpowers/specs/2026-12-31-seo-cuba-game-pages-design.md`

## Tarea 1 — Tests primero (RED)
- [x] Añadir pruebas para la declaración exacta y condicional de automatización de Cubacel/Transfermóvil.
- [x] Comprobar que ninguna página siga diciendo que todos los pagos CUP y saldo móvil requieren revisión manual.
- [x] Exigir enlaces descriptivos desde la portada a los cinco juegos.
- [x] Proteger los precios privados y evitar claims de “mejores precios” sin datos.
- [x] Ejecutar el workflow por PR, observar las pruebas rojas iniciales y corregir hasta CI verde.

## Tarea 2 — Arquitectura y enlazado interno
- [x] Añadir a la portada un bloque de enlaces descriptivos, visible y accesible, a Free Fire, Blood Strike, Mobile Legends, PUBG Mobile y Arena Breakout.
- [x] Revisar y mejorar los anchors entre hub, guías de juego, pagos, estado del pedido y About.
- [x] Evitar rutas duplicadas y conservar las URLs canónicas existentes.

## Tarea 3 — Contenido comercial por juego
- [x] Afinar title, meta description y OG/Twitter para las búsquedas de recarga en Cuba por ID.
- [x] Mantener un único H1 por página y los identificadores/regiones correctos.
- [x] Incorporar la declaración automática exacta de pagos y su alternativa de revisión, en el texto visible y las FAQ/JSON-LD.
- [x] Añadir enlaces de seguimiento y métodos de pago sin repetir bloques largos de contenido genérico.
- [x] Mantener los paquetes y precios tras iniciar sesión.

## Tarea 4 — Hub, pagos y confianza
- [x] Actualizar hub, guía de pagos, guía de seguimiento y página institucional.
- [x] Alinear FAQPage/WebPage JSON-LD con el texto visible.
- [x] Actualizar `llms.txt`, sitemap y `sw.js` con lastmod y caché nuevos.
- [x] Incluir el nuevo texto y FAQ en las guías de Pase Booyah y membresías Mobile Legends.

## Tarea 5 — Verificación
- [x] Node tests: suite SEO y suites adyacentes — SUCCESS.
- [x] Comprobar JSON-LD de todas las páginas modificadas parseable.
- [x] Verificar título, descripción, H1 único, canonical, anchors, sitemap, llms.txt y ausencia de tarifas privadas en las guías.
- [x] Inspeccionar diff: no hay cambios de lógica de pagos, checkout, Supabase ni backend.
- [x] CI verde en el SHA exacto b18126f93fd5f7c057f8c61a126129efcbe320a0; PR permanece en Draft y sin merge.

## Pendiente del propietario
- Para publicar el claim “tenemos los mejores precios del mercado” se necesita una comparación actual de precios de los mismos productos/regiones y métodos. Hasta entonces, no se afirmará como hecho.
- La prueba física de lector y un pago real controlado para ETECSA y Transfermóvil siguen siendo tareas separadas de salida de mantenimiento; el texto público describe la lógica de conciliación con su condición de evento válido y único, no una garantía incondicional.


## Implementación actual — 31-12-2026

- [x] Benchmark de Next Level Official y Francho Shop: páginas comerciales por juego, guías independientes, pasos por ID/región, FAQs y enlaces al catálogo.
- [x] Actualizadas la portada, el hub, las cinco páginas de juego y las páginas de pagos, seguimiento, información, Pase Booyah y pases Mobile Legends.
- [x] Texto operativo: Cubacel/ETECSA y Transfermóvil pueden confirmarse automáticamente con aviso válido y coincidencia exacta y única; si no llega o hay ambigüedad, pasan a revisión manual. EnZona, MiTransfer, Banca Remota/iPhone y USDT continúan manuales.
- [x] Títulos, descripciones, Open Graph/Twitter y nodos WebPage del JSON-LD alineados. Cada página revisada conserva un solo H1 y descripción inferior a 160 caracteres.
- [x] Añadidos cinco enlaces descriptivos de búsqueda a páginas de juegos en la portada.
- [x] Actualizados llms.txt, lastmod del sitemap y caché PWA a shell-v257; añadido Blood Strike al app shell.
- [x] No se ha afirmado «los mejores precios del mercado»: falta comparación vigente, producto por producto, que pruebe ese superlativo. El contenido sí explica que el precio se ve después de iniciar sesión y antes de confirmar.
- [x] CI final run 53000824908 SUCCESS: pruebas de tienda/SEO/promociones y PostgreSQL 17 SUCCESS sobre el mismo HEAD b18126f93fd5f7c057f8c61a126129efcbe320a0.
- [x] Revisión del diff contra main: 26 archivos, solo páginas públicas, sitemap, llms.txt, Service Worker, pruebas y documentación; no hay cambios de backend ni de lógica de pagos.
- [x] PR #201 Draft, base main, sin merge. Producción sigue en su SHA original.
- [x] Verificado CASTLE_MAINTENANCE_ENABLED=true; la tienda no se ha abierto al público.
- [ ] No fusionar ni desplegar sin aprobación expresa. Mantener activo el modo mantenimiento.
