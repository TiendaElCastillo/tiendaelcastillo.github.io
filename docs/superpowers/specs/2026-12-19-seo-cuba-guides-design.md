# Diseño SEO: recargas de juegos por ID en Cuba

**Fecha:** 19 de diciembre de 2026  
**Sitio:** https://tiendaelcastillo.github.io/

## Intención

Aumentar el descubrimiento orgánico y las visitas cualificadas desde Cuba, especialmente para recargas de Free Fire y productos de pases/membresías que el sitio ya anuncia. Resolver la separación entre las guías actuales, la portada y las URLs históricas sin crear páginas casi duplicadas.

## Evidencia observada

- Search Console, Cuba, 16-09-2026 a 16-12-2026: 87 clics, 1.164 impresiones, CTR 7,47 % y posición media 7,2.
- El 98 % aproximado de las impresiones del periodo procede de móviles (1.142 de 1.164).
- La consulta «como recargar diamantes en free fire desde cuba android» tiene 2 clics y 6 impresiones, posición media 10,3; Search Console la atribuye a `/tienda-el-castillo/recargas-juegos-cuba.html`, una ruta histórica.
- La inspección de Google aún marca `/recargar-free-fire-cuba.html` y la landing del canal de WhatsApp como URLs desconocidas.
- Auditoría técnica del 19-12-2026: 11/11 páginas rastreadas, HTTP 200, indexables y sin incidencias detectadas.
- Lighthouse móvil anterior: portada 88 rendimiento, 87 accesibilidad y 100 SEO; guía de pagos 97 rendimiento, 88 accesibilidad y 100 SEO.

Los datos de palabras clave y SERP de OpenSEO no se presentarán como volúmenes o posiciones de Cuba porque la herramienta no ofrece ese mercado. Las consultas de Search Console son la fuente principal.

## Enfoques considerados

1. Crear muchas páginas por juego y variaciones de palabra clave: descartado porque repetiría la misma intención y podría fragmentar señales.
2. Mantener las guías actuales, reforzar la portada y los enlaces internos, ampliar la guía de Free Fire con instrucciones Android y crear dos páginas de intención comercial diferenciada para los pases que el sitio ya anuncia: elegido.
3. Cambiar solo títulos y metadatos: insuficiente, porque no corrige la distribución interna de enlaces ni cubre las búsquedas específicas sobre pases.

## Diseño elegido

- La portada tendrá un H1 claro sobre recargas por ID en Cuba y un bloque visible de enlaces a las guías públicas.
- La guía actual de Free Fire responderá explícitamente a la consulta desde Android y enlazará a una página distinta sobre el Pase Booyah.
- Se crearán páginas independientes para el Pase Booyah de Free Fire y los pases/membresías de Mobile Legends. Explicarán ID, región, selección y proceso de pago, sin publicar precios ni prometer que una variante concreta esté disponible en todo momento.
- El hub enlazará a ambas páginas nuevas; las guías de Free Fire y Mobile Legends enlazarán a su página especializada.
- Se eliminarán las restricciones de zoom del viewport en las páginas públicas principales.
- Se actualizarán sitemap.xml, llms.txt y el app shell del service worker para que las nuevas guías se descubran y estén incluidas en la caché ligera.

## Restricciones y no objetivos

- No modificar autenticación, registro, checkout, pagos, catálogo, precios, Coronas, pedidos, datos de clientes, Supabase ni integraciones de proveedores.
- No mostrar paquetes ni precios a visitantes sin iniciar sesión.
- No mencionar proveedores, no inventar cifras, testimonios, disponibilidad de SKU ni tiempos de entrega.
- Conservar las rutas canónicas actuales y las redirecciones históricas.
- Publicar únicamente tras pruebas automáticas y revisión del diff.
- No solicitar indexación ni enviar URLs a Google; el propietario hará ese paso desde Search Console.
