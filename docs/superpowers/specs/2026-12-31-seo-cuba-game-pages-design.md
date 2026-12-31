# SEO Cuba: arquitectura por juego y pagos confirmados de forma automática

## Objetivo
Aumentar la relevancia orgánica de Tienda El Castillo para búsquedas en Cuba relacionadas con recargar cada uno de los cinco juegos ofrecidos, reforzando páginas públicas útiles, enlaces internos y la explicación exacta de pagos y seguimiento. No se promete una posición fija ni un primer puesto garantizado.

## Evidencia de mercado consultada (31-12-2026)
- Next Level mantiene páginas comerciales específicas por juego y guías informativas independientes. La página de Free Fire menciona Player ID, región, métodos de pago y verificación; su guía responde qué se necesita, los pasos, la región LATAM, dudas frecuentes y enlaza al catálogo.
- Francho Shop también mantiene una página comercial por juego y guías de apoyo. Usa títulos transaccionales con el juego, Cuba, ID y método de pago; organiza paquetes, pasos y preguntas frecuentes.
- La guía/hub de Next Level conecta sus páginas individuales de juegos y explica el proceso de compra y qué hacer ante incidencias.
- No se copian textos, imágenes, precios, testimonios, puntuaciones ni afirmaciones no verificadas de competidores.

## Estado y brechas propias
- Ya existen páginas individuales para Free Fire LATAM, Blood Strike Global, Mobile Legends Global, PUBG Mobile Global y Arena Breakout Mobile Global, más un hub de recargas por ID.
- La portada ya contiene enlaces HTML a las guías, pero la mayoría de los enlaces más útiles están concentrados en el pie de página; falta un bloque claro y visible de enlaces descriptivos dentro de la página pública.
- Varias guías, preguntas frecuentes y texto estructurado siguen afirmando incorrectamente que todos los pagos por transferencia CUP y saldo móvil requieren revisión manual.
- Search Console Cuba (30-Nov a 27-Dec) registró 1.589 impresiones, 105 clics, CTR 6,61 % y posición media 6,7. Es una base de medición, no una promesa de resultados futuros.
- La guía actual de Free Fire todavía aparece como URL no reconocida en Search Console; el hub raíz y la portada sí están indexados.

## Verdad operativa de pagos que puede publicarse
El Saldo móvil Cubacel (ETECSA) y Transfermóvil se confirman automáticamente cuando el sistema recibe una notificación válida y la relaciona con un único pedido o depósito mediante coincidencia exacta. Si la notificación no llega, no coincide o es ambigua, el pago pasa a revisión manual. EnZona, MiTransfer, Banca Remota/iPhone y USDT requieren revisión manual.

No afirmar confirmación automática incondicional ni entrega instantánea. La captura por sí sola no confirma que el dinero haya llegado. No equiparar Transfermóvil con todas las modalidades de transferencia CUP.

## Política de precios
Los paquetes y precios se muestran después de iniciar sesión y antes de confirmar la compra. No afirmar “los mejores precios del mercado”, “los más baratos” ni una comparación equivalente mientras no exista una comparación actual, paquete a paquete, con región, método de pago, comisiones y fecha. No exponer precios privados en el contenido público.

## Cambios previstos
1. Añadir en la portada un bloque rastreable y visible con enlaces descriptivos a las cinco páginas por juego.
2. Corregir texto visible, preguntas frecuentes y JSON-LD para explicar las reglas automáticas de Cubacel/ETECSA y Transfermóvil, y el fallback manual.
3. Revisar títulos, descripciones, H1 y enlaces contextuales de las páginas por juego sin duplicar sus contenidos propios de ID, región y producto.
4. Actualizar el hub general, la guía de pagos, la guía de seguimiento y la página institucional, además de la guía del Pase Booyah y la de pases de Mobile Legends.
5. Alinear `llms.txt`, sitemap lastmod y caché del service worker con el contenido actualizado.

## Límites
- No alterar precios reales, catálogo, lógica del checkout, pagos, cartera, pedidos, Supabase, funciones, secretos ni modo mantenimiento.
- No quitar la pantalla de mantenimiento ni abrir la tienda al público.
- Mantener el contenido en español de Cuba, los precios y paquetes tras iniciar sesión y la identidad azul/blanco.
- No copiar competidores ni inventar opiniones, ventas, garantías, descuentos o comparaciones.
- Todo el trabajo permanece en una rama de desarrollo basada en el main actual; no fusionar ni desplegar sin aprobación expresa.
