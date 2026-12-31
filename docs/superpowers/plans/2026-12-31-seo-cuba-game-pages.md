## Posicionamiento de precios — revisión comparativa 31-12-2026

- [x] Consultar referencias públicas de Free Fire y Mobile Legends, y comparar el catálogo activo propio en lectura de solo lectura.
- [x] Incorporar en portada, hub, cinco páginas de juego e institucional el mensaje aspiracional: “Trabajamos cada día para ofrecerte los mejores precios del mercado cubano”, acompañado de la invitación a comparar paquete, bonificaciones y método antes de confirmar.
- [x] Mantener los precios detrás del inicio de sesión; no insertar tarifas internas ni alterar el 13 % de margen o ninguna configuración de precios.
- [x] Añadir prueba de regresión para asegurar que la frase se comunica como objetivo y no como garantía absoluta.
- [x] CI GitHub Actions run 53007566814 SUCCESS sobre commit 2970c1ef97182876ed7962a8c957d0301f4416b4: Node/SEO/promociones y PostgreSQL 17 SUCCESS.
- [x] Revisión estática de ocho páginas: mensaje aspiracional presente, transparencia de precio antes de confirmar y cero tarifas concretas en las páginas de juego.
- [ ] No afirmar en publicidad que Tienda El Castillo es actualmente la más barata en todos los productos y métodos hasta completar una cesta equivalente por competidor.


## Investigación de estructura y vocabulario de tiendas visibles en Google — 31-12-2026

### Evidencia de búsqueda propia (Search Console, Cuba)
Ventana final 28-09-2026 a 28-12-2026, filtro país CUB:
- «recargar diamantes free fire por id en cuba»: 2 clics y 8 impresiones en la URL histórica del hub; posición media 4.1.
- «como recargar diamantes en free fire desde cuba android»: 2 clics y 10 impresiones en la URL histórica; 9.8.
- «recarga diamantes por saldo free fire cuba»: 1 clic y 6 impresiones en la portada; posición 3.
- La página histórica /tienda-el-castillo/recargas-juegos-cuba.html concentró 4 clics y 28 impresiones; la portada, 5 clics y 12 impresiones. La ficha específica de Free Fire todavía no concentra esas consultas en el corte consultado. La muestra visible es pequeña y Search Console puede omitir consultas poco frecuentes.

### SERP móvil observado para Cuba (snapshot, 31-12-2026)
- «recargar diamantes free fire por id en cuba»: Next Level Official #1; Google mostró preguntas sobre recargar solo con ID.
- «recargas de juegos en cuba»: Next Level Official #1, Speedy Sells #2 y Proyecto Gamedin #3.
- «recargar blood strike cuba»: un resultado social #1, Lootbar #2, Bonoxs #3 y Next Level #4; preguntas relacionadas: dónde recargar y cómo hacerlo por ID.
- Estas posiciones son capturas puntuales de Google, no rankings estables ni garantías.

### Patrones observados en páginas de referencia
- Francho Shop: catálogo/hub que distribuye a landings de cada juego; páginas que describen paquete/moneda, Player ID, región, pasos de compra, métodos locales y FAQ.
- Next Level Official: guías separadas por juego y guías independientes de pagos; títulos directos como «Cómo recargar… en Cuba», secciones de ID/servidor/versión, pasos y preguntas frecuentes.
- Proyecto Gamedin: navegación hacia catálogo de juegos, explicación de recarga por ID, medios CUP/saldo y sección institucional.
- Google recomienda una arquitectura enlazada y rastreable (inicio → categoría → página específica), enlaces internos con texto descriptivo, títulos útiles y contenido original. No copiar textos, imágenes, precios, reseñas ni afirmaciones de volumen, automatización o entrega de los competidores.

### Aplicación realizada en esta rama
- Free Fire: título orientado a «Diamantes Free Fire por ID en Cuba»; descripción conserva «recarga», UID y LATAM.
- Blood Strike: H1 y descripción incorporan «Oro (Gold)», Global e ID de jugador; mantiene la distinción frente a MENA.
- Mobile Legends: título y H1 incorporan «diamantes» y «User ID + Zone ID» como identificadores conjuntos.
- PUBG Mobile: título y H1 incorporan «UC» y «Character ID».
- Arena Breakout: título enfatiza «Mobile» y Player ID; el texto mantiene la aclaración de que no es Arena Breakout: Infinite para PC.
- Portada: anchors de Blood Strike, Mobile Legends y PUBG Mobile incluyen el nombre de la moneda/elemento buscado además del identificador; los enlaces siguen apuntando a sus páginas propias.
- Guía de pagos: H1 alineado con «Cómo pagar recargas de juegos en Cuba».
- Añadida prueba para sincronizar title, meta description, Open Graph, Twitter, H1 y WebPage JSON-LD en las cinco fichas; además comprueba que exista un solo H1 y la indexabilidad.

### Límites y siguiente verificación
- No se inventan volúmenes de búsqueda: las frases proceden de GSC y de páginas/PAA observadas, sin comprar datos externos de keywords.
- El SERP disponible para Mobile Legends no devolvió datos utilizables; no se presenta como oportunidad confirmada por volumen.
- No se crean páginas nuevas ni duplicadas ni se alteran las rutas canónicas, redirects históricos, sitemap, precios, métodos de pago o backend.
- [x] CI GitHub Actions run 53017321001 terminó SUCCESS sobre HEAD 7a747c5a03d92b144bbcd63111bfae26528a4d1c: pruebas automatizadas Node/SEO/promociones y PostgreSQL 17 SUCCESS. Revisión estática adicional: cinco fichas con title y description de hasta 60/160 caracteres, un H1, canonical/robots indexables y title/meta/OG/Twitter/WebPage JSON-LD sincronizados.
