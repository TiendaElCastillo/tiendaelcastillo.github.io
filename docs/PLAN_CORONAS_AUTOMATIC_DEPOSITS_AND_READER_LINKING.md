# Plan — recargas automáticas de Coronas y enlace del lector

**Fecha:** 30-12-2026  
**Rama:** `feat/coronas-reader-auto-reconciliation-20261230`  
**Base:** `main` en `6854abbede10553a76f06f350bc69bc9bcaad8f6`  
**Issue:** #190  
**Entorno de datos:** producción `kfllglkfncebpknnugnx`; staging `kmotmgpzmeooznyymcxl`.

## Alcance aprobado por el propietario

- Todo el flujo de desarrollo y documentación se ejecuta desde el Redmi Note 13 mediante GitHub y las conexiones MCP. No solicitar PC, terminal local ni Kilo Code.
- Preparar las migraciones y el código en una rama de desarrollo, probar con GitHub Actions/PostgreSQL 17 y solo entonces aplicar una migración aditiva a producción mediante Supabase MCP.
- No copiar staging a producción ni ejecutar migraciones de staging: staging tiene 87 migraciones frente a 169 en producción y ambas historias divergen.
- Preservar los pedidos directos de saldo móvil que ya se concilian por ETECSA. El lector debe seguir guardando el vínculo exacto a pedido web y mostrando el código de pedido.
- Las recargas de Coronas se acreditan automáticamente solo por los métodos con evidencia y conciliación servidor-servidor: ETECSA/saldo móvil y Transfermóvil/PAGOxMOVIL.
- EnZona, Bolsa MiTransfer, iPhone/Banca Remota y USDT permanecen manuales. EnZona no se aprueba por el SMS aislado: sigue requiriendo verificación independiente del abono.
- Conservar snapshot de tasa y crédito calculado de cada depósito. Cambiar las tasas de panel no modifica depósitos anteriores.
- Bono de bienvenida del 3 % se consume una sola vez al aprobar la primera recarga, automática o manual. No pagar el referido del 5 % por un depósito: el referido se mantiene ligado a la primera compra completada del invitado.
- No modificar precios de juegos, el catálogo, las credenciales ni el modo mantenimiento.

## Diseño de conciliación global

Un evento firmado solo puede consumirse por un destino. La búsqueda cuenta conjuntamente los candidatos compatibles de `orders` y `wallet_deposits`:

1. Cero candidatos: el evento permanece pendiente y se podrá reintentar cuando el cliente termine de subir el comprobante.
2. Un solo pedido web elegible: se conserva la conciliación actual y el despacho protegido a Central One.
3. Un solo depósito de Coronas elegible: se confirma el pago y se acredita la cartera dentro de la misma transacción.
4. Dos o más candidatos entre pedidos y depósitos: `ambiguous`; no se confirma pedido, no se acredita Coronas y no se despacha a Central One.
5. Evento duplicado/replay, teléfono/importe/referencia/destino distintos, lector revocado o comprobante ausente: sin acreditación automática.

Los disparadores deben cubrir ambos órdenes de llegada: aviso antes del pedido/depósito y pedido/depósito antes del aviso. La operación automática usa bloqueos de fila, referencias únicas, transacciones y una clave idempotente; no usa capturas por sí solas como prueba de abono.

## Cambios de esquema previstos (solo aditivos)

- Añadir `wallet_deposits.payment_submethod` para diferenciar Transfermóvil, EnZona, MiTransfer y Banca Remota/iPhone; los registros históricos conservan `NULL`.
- Enlazar eventos ETECSA y PAGOxMOVIL con `wallet_deposits` mediante FK/índices únicos, sin quitar los vínculos existentes a `orders`.
- Guardar el origen de confirmación y el identificador exacto del evento en el depósito.
- Añadir una función privada de acreditación automática, transaccional, invocable solo por el flujo `service_role`, más las rutas de revisión manual existentes.
- Mantener RLS, permisos privados y Storage privado; no exponer nuevas funciones de crédito a anon/authenticated.

## Requisitos de interfaz

- En el asistente de recarga de Coronas, Transferencia CUP muestra submétodos. Solo Transfermóvil y ETECSA indican acreditación automática condicionada a coincidencia exacta; EnZona, MiTransfer e iPhone dicen revisión manual.
- Cada opción exige solo los datos que realmente usa: Transfermóvil referencia y móvil remitente; EnZona/MiTransfer referencia y captura; iPhone captura, sin inventar referencia o teléfono. Saldo móvil exige teléfono remitente y captura ETECSA.
- Las tasas siguen leyendo `wallet_settings.cup_per_corona` y `mobile_units_per_corona`; no duplicarlas por submétodo.
- El lector conserva su historial general de ingresos externos (por ejemplo, perfumes). Un ingreso sin pedido web no se convierte en pedido ni se acredita a Coronas.
- El resumen financiero/historial debe mostrar el código del pedido cuando exista conciliación web; si el evento corresponde a un depósito, mostrarlo como recarga de cartera, no como pedido de juego.

## Pruebas obligatorias

- Red/green de TDD para método y flujo de depósito.
- Compatibilidad con depósitos históricos, tasas históricas y comprobantes ya almacenados.
- ETECSA: evento primero, depósito primero, evento primero + orden, depósito + orden con importe/teléfono idénticos, duplicado, revocado, hora no fiable, retraso, más de un candidato.
- Transfermóvil: destinatario BANDEC exacto, importe/referencia/fecha/teléfono, evento duplicado, colisión de referencia, candidato pedido+depósito, cuenta no autorizada.
- Métodos manuales: EnZona, MiTransfer, iPhone y USDT nunca se aprueban por el lector.
- Bono del 3 % exactamente una vez; referido 5 % sin cambios.
- Android: código de pedido visible/buscable y aviso externo sin pedido web preservado.
- CI completo: Node, PostgreSQL 17, análisis de sintaxis, APIs Edge y pruebas/build Android cuando se modifique el lector.

## Despliegue y reversión segura

- No usar Supabase Branching: requiere plan de pago y la cuenta está en Free.
- No ejecutar `apply_migration` hasta que las pruebas de PostgreSQL 17 y el diff estén revisados.
- Aplicar una única migración aditiva en producción por Supabase MCP, verificar constraints, índices, funciones y advisors inmediatamente.
- No cambiar el código desplegado del lector/Edge Function en producción hasta que su contrato SQL esté presente.
- Mantener una reversión por desactivación de los nuevos triggers/funciones. No borrar columnas ni movimientos de cartera acreditados; no hacer una reversión destructiva de datos.
- El respaldo completo de toda la base y Storage sigue sin poder descargarse por esta conexión; por ello esta fase no sobrescribe ni reinterpreta datos históricos y no toca datos de clientes existentes.

## Estado al crear este plan

- No se han ejecutado escrituras en Supabase.
- No se han cambiado datos, tablas, tasas, depósitos ni movimientos de producción.
- La rama se creó desde el `main` actual.
