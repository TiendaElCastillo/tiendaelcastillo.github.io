# SEO orgánico en Cuba y páginas de pases - Implementation Plan

> **For agentic workers:** Use the native execution approach in this session. Steps use checkbox syntax for tracking.

**Goal:** Mejorar la estructura SEO pública de Tienda El Castillo para búsquedas cubanas de recargas por ID, y dejar dos nuevas guías indexables sin exponer datos comerciales privados.

**Architecture:** Sitio HTML estático en GitHub Pages. Se conserva la arquitectura actual y los datos estructurados JSON-LD por página; las guías nuevas se incorporan a enlaces internos, sitemap, llms.txt y caché del service worker. No se añaden dependencias.

**Tech Stack:** HTML, JSON-LD Schema.org, XML sitemap, llms.txt, service worker y pruebas Node.js integradas en GitHub Actions.

**Spec:** docs/superpowers/specs/2026-12-19-seo-cuba-guides-design.md

## Global Constraints

- El mercado de búsqueda prioritario es Cuba y el idioma es español de Cuba.
- Los precios y paquetes concretos solo se muestran después de iniciar sesión.
- Free Fire está configurado para LATAM; Mobile Legends: Bang Bang está configurado para Global y requiere User ID + Zone ID.
- Las compras con Coronas ya acreditadas se procesan automáticamente; los depósitos y pagos externos se revisan antes de autorizar una recarga.
- No prometer entregas instantáneas ni mencionar proveedores.
- No alterar auth, pagos, checkout, catálogo, precios, Coronas, pedidos, Supabase o secretos.
- No ejecutar cambios directamente en producción sin pasar por revisión, pruebas y aprobación ya concedida para esta tarea.
- No solicitar indexación a Google; el dueño lo hará manualmente.

## Review Focus

- Las nuevas páginas no deben incluir precios ni afirmar que un producto concreto está siempre disponible.
- Las páginas de pases deben usar los identificadores y regiones correctos.
- Las preguntas de FAQ visibles deben coincidir exactamente con FAQPage JSON-LD.
- Las nuevas URLs deben aparecer en sitemap, llms.txt, enlaces internos y service worker.
- Las correcciones de viewport deben permitir zoom sin afectar el funcionamiento de la aplicación.

---

### Task 1: Escribir pruebas SEO de regresión

**Files:**
- Create: `tests/seo-cuba-pages.test.cjs`
- Modify: `.github/workflows/checkout-reliability.yml`

- [ ] Añadir pruebas para las dos nuevas guías, sus títulos/descripciones/canónicos, H1 único, WebPage/FAQPage/BreadcrumbList y FAQ visible.
- [ ] Añadir pruebas para los enlaces desde portada, hub y guías correspondientes.
- [ ] Añadir pruebas para sitemap, llms.txt y cache shell-v224.
- [ ] Añadir pruebas que detecten restricciones `maximum-scale=1` y `user-scalable=no` en las páginas públicas principales.
- [ ] Incluir el nuevo archivo de pruebas en el comando Node.js de GitHub Actions.
- [ ] Abrir un PR temporal de prueba y verificar que el nuevo test falla por la ausencia de las páginas y enlaces esperados.

### Task 2: Crear las dos guías específicas

**Files:**
- Create: `pase-booyah-free-fire-cuba.html`
- Create: `pases-mobile-legends-cuba.html`

- [ ] Crear la guía del Pase Booyah: Free Fire LATAM, UID/Player ID, revisión de región, selección del producto que aparece tras iniciar sesión, pagos y seguimiento.
- [ ] Crear la guía de pases/membresías de Mobile Legends: Global, User ID + Zone ID, verificación de producto/duración en la cuenta, pagos y seguimiento.
- [ ] Mantener las páginas sin precios, reseñas inventadas ni afirmaciones de stock permanente.
- [ ] Mantener title y description breves, canonical, hreflang es-CU, metadatos sociales y JSON-LD coherente con el contenido visible.

### Task 3: Conectar el contenido y mejorar móvil

**Files:**
- Modify: `index.html`
- Modify: `recargas-juegos-cuba.html`
- Modify: `recargar-free-fire-cuba.html`
- Modify: `recargar-mobile-legends-cuba.html`
- Modify: las páginas públicas principales restantes que tengan viewport restrictivo.

- [ ] Añadir navegación pública desde la portada a las guías sin mostrar precios.
- [ ] Alinear el H1 y metadatos de portada con recargas por ID en Cuba.
- [ ] Ampliar la guía Free Fire con pasos concretos desde Android para la consulta ya observada en Search Console.
- [ ] Enlazar las nuevas páginas desde el hub y las guías del juego correspondiente.
- [ ] Permitir el zoom del navegador en las páginas públicas principales, eliminando `maximum-scale=1` y `user-scalable=no`.

### Task 4: Publicación técnica de las páginas nuevas

**Files:**
- Modify: `sitemap.xml`
- Modify: `llms.txt`
- Modify: `sw.js`
- Modify: pruebas existentes que esperan el número de versión del app shell.

- [ ] Añadir las dos URLs nuevas al sitemap con lastmod 2026-12-19.
- [ ] Añadir referencias correctas a llms.txt.
- [ ] Añadir las nuevas guías al app shell y subir la versión a shell-v224.
- [ ] Actualizar las expectativas de pruebas afectadas por la versión de caché.

### Task 5: Verificación y despliegue

- [ ] Ejecutar el workflow completo de GitHub Actions: suite Node.js y comprobación de scripts incrustados.
- [ ] Revisar el diff completo y confirmar que solo cambian archivos SEO/accesibilidad/pruebas/documentación.
- [ ] Comprobar el estado HTTP y el contenido de las 13 URLs públicas tras desplegar.
- [ ] Ejecutar nueva auditoría SEO del dominio.
- [ ] Inspeccionar las nuevas URLs y la guía Free Fire en Search Console.
- [ ] Entregar los enlaces directos de Search Console para que el propietario solicite la indexación manual.
