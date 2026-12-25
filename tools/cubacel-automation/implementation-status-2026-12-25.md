# Tienda El Castillo — automatización CUP y EnZona (25-12-2026)

## Rama y seguridad de despliegue
- Desarrollo: `feature/cup-submethods-enzona-hipone`.
- PR #151 hacia `feature/ete-cubacel-backend-v1`; permanece en borrador.
- Producción `main` y Supabase de producción no se modificaron.
- No se realizaron pagos ni recargas reales.

## Checkout y administración
- El cliente elige un submétodo dentro de Transferencia CUP: `transfermovil`, `enzona`, `mitransfer` o `hipone`.
- El submétodo se conserva en el intento de comprobante, RPC y pedido; la lista administrativa carga `payment_submethod` y filtra por método.
- Transfermóvil requiere referencia de operación; móvil remitente opcional.
- EnZona requiere referencia y monto; no requiere que el SMS incluya tarjeta receptora.
- MiTransfer e Hipone se muestran como opciones distintas, pero siguen manuales. Hipone no tiene confirmación SMS.
- En el proyecto staging, las filas de configuración activas todavía son Transferencia CUP, Saldo móvil y USDT. Hipone y MiTransfer no se deben habilitar a clientes hasta guardar sus instrucciones/número receptor en el panel.

## EnZona
- Parser Android estricto para el formato observado por el propietario: `ENZONA transferencia recibida Importe: 700.00 CUP No.: ...`.
- El lector usa solo avisos de la aplicación SMS predeterminada; guarda campos normalizados, no el texto completo.
- Evento firmado con RSA no exportable de Android Keystore, dispositivo emparejado, nonce, huella estable, remitente, monto, moneda, referencia, paquete y marcas de tiempo.
- Edge Function `ete-cubacel-api` desplegada en staging, versión 7; incluye `sync_enzona_event`.
- La conciliación compara importe + referencia y admite aviso anterior al pedido o pedido anterior al aviso. Un duplicado exacto es idempotente; la misma referencia con payload contradictorio queda en conflicto.
- El claim de Central One valida evento conciliado, pedido, comprobante almacenado, ID validado y producto elegible antes de reclamarlo.
- PAGOxMOVIL queda aislado para Transfermóvil; no debe confirmar MiTransfer.

## Pruebas en staging
- Prueba SQL transaccional con datos sintéticos: aviso EnZona sin pedido -> insertar pedido completo -> evento `matched`, pedido `processing`, origen `enzona` -> claim protegido de Central One exitoso.
- Pruebas de duplicado exacto y de referencia repetida con importe alterado.
- Todas las transacciones se revirtieron. Recuento posterior: cero dispositivos, nonces, eventos EnZona, auditorías, pedidos de prueba, validaciones y objetos de prueba persistentes.
- El claim se probó en base de datos; no se llamó a Central One ni se creó una recarga real.

## Bloqueos y próximos pasos
1. CI de PR #151 completada con éxito en el commit `218b08d666c38ee82f441d9e5e336cd8e2d52288`: pruebas de parser/conciliación, APIs Edge, checkout/SEO/promociones, PostgreSQL 17, pruebas unitarias Android y compilación del APK diagnóstico.
2. Se añadió una regresión que confirma que un aviso PAGOxMOVIL con destino por teléfono (MiTransfer) no se interpreta como transferencia a tarjeta de Transfermóvil.
3. Prueba física pendiente en Redmi Note 13 con notificación real EnZona.
3. Staging aún no tiene Edge Function `central-one-order`, ni `pg_cron`/ `pg_net`, ni credenciales aisladas Central One. El código de despacho existe, pero no hay programación activa ni despacho real hasta configurar esos componentes de forma segura.
4. MiTransfer permanece manual hasta recibir un SMS real y validar el formato.
5. Configurar los datos receptores de Hipone y MiTransfer en el panel antes de habilitarlos.

## Migraciones canónicas en el repositorio
- `20261225123000_create_cup_submethods_and_enzona_event_ledger.sql`
- `20261225124500_add_protected_cup_submethod_checkout_rpc.sql`
- `20261225125500_restrict_pagoxmovil_to_transfermovil.sql`
- `20261225130000_add_signed_enzona_event_ingestion_and_reconciliation.sql`
- `20261225130500_add_enzona_central_one_claim_guard.sql`

Las migraciones equivalentes ya se aplicaron al staging. No aplicar nada a producción sin aprobación explícita.
