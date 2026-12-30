# Acortar motivos del Centro de soporte en móvil

**Fecha:** 30-12-2026  
**PR:** https://github.com/TiendaElCastillo/tiendaelcastillo.github.io/pull/188  
**Rama de implementación:** `feature/support-compact-mobile-labels-20261230`  
**Base:** `main` en `e7e0585353d1a7fad912152519fb4efec57655dd`

## Problema observado

La auditoría comparativa de la cuenta cliente mostró que el valor seleccionado del campo «¿Qué incidencia necesitas resolver?» queda truncado en móviles pequeños. Ejemplo: «Realicé el pago, pero no encuentro el pedido» no cabe en el selector de 338 px a 390×844 ni en el selector de 308 px a 360×800.

## Cambio aplicado

Solo se acortan las siete etiquetas visibles del selector de `index.html`:

| Valor interno | Etiqueta visible |
| --- | --- |
| `pending` | Mi pedido sigue pendiente |
| `payment` | Pagué, pero no aparece mi pedido |
| `duplicate` | Pagué dos veces una compra |
| `rejected` | Rechazaron mi pedido, pero pagué |
| `delivered` | No recibí el contenido |
| `wallet_pending` | Depósito de Coronas pendiente |
| `wallet` | Saldo o movimiento de Coronas |

Los valores usados para persistencia y procesamiento no cambian. No se toca `assets/customer-center.js`, `SUPPORT_CASES`, la creación de asunto, los campos de referencia/detalle ni el RPC `create_support_ticket`.

La shell PWA pasa de `shell-v251` a `shell-v252` para que los clientes reciban el HTML actualizado. Se actualizaron las expectativas de caché en siete suites de prueba.

## Pruebas automatizadas

- TDD: se añadió una prueba que comprueba los siete pares valor/etiqueta y limita las etiquetas visibles a 34 caracteres.
- CI PR #1097 / run `52789705232`: **SUCCESS**.
- Node: **238/238 PASS**, 0 fallos.
- Sintaxis del modo mantenimiento y cuatro scripts inline: PASS.
- Integración PostgreSQL 17: SUCCESS.

## Auditoría visual focalizada

- Workflow #214 / run `52793829195`: **SUCCESS**.
- Artefacto `visual-audit-game-detail-214`, ID `18258888117`, SHA-256 `04131451511e6ba7c4012b5794a0d4d51715e8637349f4dfdb2e8193f232a11c`.
- Informe de cuatro páginas: `comparacion-soporte-movil.pdf`; resumen: `resumen-soporte.json`.
- Comparación ANTES/main y DESPUÉS/candidato en 390×844 y 360×800.
- El valor interno `payment` permanece; la etiqueta del candidato se muestra completa en ambos viewports. La etiqueta de antes queda cortada.
- El selector mantiene 16 px de fuente y 47 px de altura; su ancho disponible es 338 px en viewport 390 y 308 px en viewport 360.
- Las siete etiquetas de la versión candidata miden como máximo 32 caracteres.
- El bloque de orientación contextual —título y mensaje largo para pago no reflejado— es idéntico antes/después.
- El PDF se renderizó y volvió a inspeccionar; las cuatro páginas y sus encabezados quedan completos.

## Seguridad y aislamiento

- Perfil cliente ficticio y servidores locales efímeros.
- 18 solicitudes Supabase interceptadas por cada snapshot/viewport (72 total); Supabase real no contactado.
- 0 tickets enviados y 0 pedidos creados.
- 0 escrituras inesperadas, 0 mutaciones externas, 0 navegación externa y 0 llamadas a Central One.
- 0 errores JavaScript.
- El botón «Enviar incidencia» solo se muestra; nunca se pulsa.
- `CASTLE_MAINTENANCE_ENABLED=true` permanece activo.

## Estado y límites

- PR #188 permanece **OPEN / DRAFT / MERGED=false**.
- No se ha publicado el cambio ni modificado el código de `main`.
- La web de producción sigue en modo mantenimiento.
- No se han modificado pagos, checkout, catálogo, precios, pedidos, wallet, backend, Supabase, RPC ni Edge Functions.
- Próximo paso: revisión y aprobación expresa del propietario antes de integrar en `main`.
