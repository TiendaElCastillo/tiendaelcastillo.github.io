# Estado de implementación — Automatización de pagos (24-12-2026)

## Entornos y protección de producción

- Repositorio: `TiendaElCastillo/tiendaelcastillo.github.io`.
- Rama de desarrollo integrada hasta ahora: `feature/ete-cubacel-backend-v1`, commit `cf779d2c165e789837c17fca59b26b0a52f73217`.
- La rama `main` continúa en `80cd3578ab8404840977cbbf57b28cd2ea577c96`; no se ha fusionado ni desplegado esta automatización en producción.
- Supabase de pruebas: `kmotmgpzmeooznyymcxl`, PostgreSQL 17.12, estado ACTIVE_HEALTHY.
- No se han realizado transferencias de prueba, depósitos reales, compras del proveedor ni recargas reales. Los eventos ETECSA/PAGOxMOVIL y las cuentas BANDEC autorizadas en staging permanecen en cero.

## Reglas de pago acordadas y ya implementadas en desarrollo

### Saldo móvil — Cubacel / ETECSA

- El lector acepta solo avisos entrantes ETECSA desde la aplicación SMS predeterminada y descarta transferencias salientes.
- Exige el importe exacto del SMS y el teléfono remitente exacto, normalizado, contra un único pedido.
- El importe canónico es `orders.price` calculado por el servidor; `payment_reported_amount` permanece NULL por diseño.
- El SMS puede llegar antes de que exista el pedido o después de que el cliente adjunte la captura. La conciliación se reintenta en ambos sentidos.
- No se acredita hasta que el pedido esté en revisión, tenga la captura realmente almacenada y el ID de jugador validado. Los duplicados, conflictos y ambigüedades no se asignan automáticamente.

### Transferencia CUP — BANDEC / PAGOxMOVIL

- El lector reconoce los dos formatos entrantes: con móvil del ordenante y sin móvil. Rechaza avisos salientes o incompletos.
- Comprueba la tarjeta/cuenta destinataria por hash contra la tarjeta activa mostrada en el checkout y la lista interna BANDEC autorizada.
- La acreditación se basa en la coincidencia exacta del importe y el Nro. de Transacción único con un solo pedido elegible.
- El móvil del ordenante es opcional. Si aparece tanto en el aviso como en el pedido, se compara; si falta en cualquiera de los dos, no bloquea la conciliación.
- Siguen siendo obligatorios un único pedido, referencia no reutilizada, captura almacenada y jugador validado. Una tarjeta diferente, importe o referencia incorrectos, varios pedidos compatibles o un evento ya consumido no generan recarga.
- La tarjeta completa no se guarda en el lector ni en la bandeja privada; se conserva el hash y los últimos cuatro dígitos.

## Despacho a Central One y demás métodos

- La rama de desarrollo amplía `central-one-order` para despachar pedidos ya confirmados por ETECSA y PAGOxMOVIL usando reclamaciones idempotentes, las mismas validaciones de catálogo/jugador/saldo y consulta posterior del estado del proveedor.
- En producción existe un cron de sincronización cada 20 segundos que llama actualmente a la función Central One desplegada allí. Esa función de producción sigue siendo la versión anterior; el código actualizado de esta rama todavía no se ha desplegado.
- El proyecto de pruebas no tiene desplegada `central-one-order` ni su programador/credenciales de Central One. Por ello, las pruebas actuales validan el código y el contrato, pero no constituyen una recarga end-to-end real.
- Las compras pagadas con Coronas conservan su flujo automático y la recuperación existente. Las recargas de la Wallet/Coronas continúan pasando por autorización administrativa.
- USDT mantiene su flujo independiente con TxID y comprobante; esta fase no añade un observador blockchain ni cambia ese método.

## Seguridad de precios en Supabase de pruebas

- Se detectó RLS desactivado en `public.pricing_settings` y `public.pricing_rate_history` en staging.
- Se aplicaron las migraciones `20261224235416_secure_pricing_settings_admin_access` y `20261224235515_align_pricing_settings_admin_security`.
- Ambas tablas tienen RLS activo. Sus políticas y permisos quedaron alineados con el modelo de producción: lectura/escritura de configuración e historial solo para administradores autenticados; no hay acceso directo para `anon`.
- La auditoría de seguridad de staging dejó cero hallazgos críticos de RLS en esas tablas. No se modificaron tasas, márgenes, productos ni precios.
- La auditoría de seguridad de producción no reportó hallazgos críticos en esas tablas y producción no fue modificada.

## Pruebas y artefactos comprobados

- PR #145 se integró solo en la rama de desarrollo y su CI terminó correctamente:
  - parser/conciliación y pruebas de checkout;
  - comprobación Deno de `ete-cubacel-api` y `central-one-order`;
  - pruebas unitarias Android y compilación APK;
  - regresión de tienda/SEO/promociones;
  - integración de migraciones PostgreSQL 17.
- El workflow posterior al merge de desarrollo volvió a terminar con éxito en parser/conciliación, Deno y compilación/pruebas Android.
- APK de diagnóstico 0.4.0 del artefacto CI `17808890092`: SHA-256 `25e0d7b9e259553c0cb224ebc8374199f441cb1e93c75773747ef0635415009b`. Es un APK debug, no release firmado, y aún no se ha validado físicamente con notificaciones reales en el Redmi Note 13.
- No se ha marcado una recarga como completada por esta implementación. Solo el estado `completed` confirmado por Central One permite declarar entregado un pedido.

## Pendiente antes de producción

1. Instalar el APK de diagnóstico final en el Redmi Note 13, habilitar el acceso a notificaciones y comprobar con la siguiente notificación legítima que el lector captura remitente, importe, cuenta/últimos cuatro, referencia y fecha según el método. No hacer pagos artificiales.
2. Revisar el resultado real de la sincronización segura del lector y conciliar una notificación legítima con datos de un pedido de prueba, sin llamar al proveedor.
3. Completar la verificación de la ruta de despacho con credenciales de pruebas aisladas o en un entorno controlado sin compras reales.
4. Firmar el APK de distribución con una clave persistente y protegida; no distribuir una compilación debug como actualización permanente.
5. Revisar y aprobar por separado cualquier migración/despliegue/actualización de Edge Functions y cron en producción. No fusionar a `main` ni publicar hasta la autorización final del propietario.


## Actualización de conciliación demorada, pedidos duplicados y reembolsos — 25/12/2026

### Decisiones del propietario

- Las notificaciones ETECSA y PAGOxMOVIL pueden llegar tarde o no llegar de inmediato. La ausencia temporal de aviso no demuestra que el cliente no haya pagado; se conserva el evento pendiente y se reintenta.
- Si una notificación coincide con varios pedidos, solo puede asignarse al pedido más antiguo. Si ese pedido sigue incompleto (captura o validación), el evento permanece pendiente y no salta al siguiente pedido.
- Para ETECSA se estableció una ventana automática acotada de ±60 minutos porque el SMS no aporta un timestamp bancario fiable. Fuera de ese límite no se acredita automáticamente y requiere revisión; la ventana no se amplía indefinidamente.
- PAGOxMOVIL continúa usando importe, tarjeta destinataria y referencia de transacción única; el móvil del ordenante es opcional como factor adicional.
- Una devolución de Coronas al cliente solo ocurre después de que Central One confirme expresamente `refund.refunded = true`. Un estado fallido/rechazado sin reembolso real no acredita saldo.
- El equivalente en Coronas se toma de `orders.wallet_refund_amount`, snapshot USD guardado al crear el pedido. No se recalcula con tarifas CUP ni precios actuales.
- El movimiento de devolución debe registrarse una sola vez. Eventos no conciliados, comprobantes no almacenados o pedidos sin verificación no pueden recibir el abono.

### Cambios nuevos en desarrollo

- Migración `20261225004254_payment_event_oldest_order_and_delayed_notices.sql`: los conciliadores ETECSA y PAGOxMOVIL seleccionan el pedido creado primero, registran auditoría de candidatos duplicados y aplican la ventana de 60 minutos a ETECSA y a su reclamación previa al despacho.
- Helpers `tools/cubacel-automation/core.mjs` y pruebas alineados con la selección del pedido más antiguo, la espera del pedido antiguo incompleto y el bloqueo de reutilización de un pedido ya consumido.
- Migración `20261225004216_allow_verified_auto_payment_refunds.sql`: la RPC `public.refund_wallet_order_after_provider_refund` mantiene obligatoria la confirmación del reembolso de Central One. Acepta pago externo confirmado manualmente o evento ETECSA/PAGOxMOVIL conciliado y vinculado exactamente al pedido; exige captura almacenada y acredita el snapshot USD de forma idempotente.
- Ambas migraciones se aplicaron únicamente en Supabase staging `kmotmgpzmeooznyymcxl`; sus versiones coinciden con el historial de staging.
- Verificación de staging: la RPC de reembolso solo concede ejecución a `service_role`; `anon` y `authenticated` no pueden ejecutarla. La consulta confirma soporte de eventos ETECSA y Transfermóvil, requisito de reembolso confirmado por el proveedor y uso del snapshot USD. Ambos conciliadores seleccionan el pedido más antiguo.
- No se cargaron cuentas reales, SMS, pedidos ni comprobantes; no se efectuaron transferencias, compras ni recargas reales.

### GitHub Actions y estado al cierre de esta actualización

- Workflow más reciente consultado: run `51696111735`, commit `50c3a4d4fc7a1ad6dc61da08579af12ab37ea797`.
- Jobs `Probar lectura y conciliación` y `Validar APIs de pagos y Central One`: SUCCESS.
- Job `Compilar lector Android de diagnóstico`: al último chequeo seguía ejecutando pruebas unitarias Android; compilación APK y guardado del artefacto aún pendientes. No se considera workflow completo hasta que termine.
- Los correos Gmail de fallos de intentos intermedios corresponden a commits anteriores durante el ajuste de pruebas. El run más reciente es el que debe usarse para informar el estado definitivo.
- Rama de desarrollo actual al guardar esta nota: `feature/ete-cubacel-backend-v1`, HEAD `50c3a4d4fc7a1ad6dc61da08579af12ab37ea797`.
- Producción `main` permanece en `80cd3578ab8404840977cbbf57b28cd2ea577c96`. No se fusionaron cambios a `main`, no se desplegaron funciones/migraciones nuevas en producción y no se cambiaron precios.

### Pendientes antes de activar producción

1. Esperar el resultado final del job Android del run más reciente y usar el APK solo si compilación y pruebas terminan en verde.
2. Validar el lector físicamente en el Redmi Note 13 con avisos legítimos; no generar transferencias artificiales.
3. Ejecutar pruebas controladas con datos sintéticos para eventos tardíos, pedido previo/posterior, duplicados, pedido antiguo pendiente y reintentos.
4. Comprobar la ruta de despacho con un entorno y credenciales aisladas, sin gastar saldo real.
5. Confirmar que un fallo de Central One con reembolso externo pendiente mantiene la devolución pendiente y no acredita Coronas.
6. Revisar por separado los despliegues, cron y migraciones productivas, y solicitar autorización explícita antes de modificar producción.


## Investigación de notificaciones CUP y barrera de abono bancario — 25/12/2026

### Conclusiones de la investigación externa

- PAGOxMOVIL no es universal. Es el remitente documentado de Transfermóvil.
- EnZona utiliza el remitente EnZona para los SMS al receptor; la documentación de la plataforma limita su SMS a transferencias a tarjeta y pagos por QR. El parser todavía no se ha implementado porque falta una muestra real del formato completo.
- BANDEC permite activar en Kiosco Bandec notificaciones de cada transferencia recibida/enviada, pagos/operaciones de EnZona, Transfermóvil y Kiosco, depósitos y otros movimientos. Puede entregarlas por SMS o correo. También se puede seleccionar toDus como canal de notificación. No se ha confirmado todavía el sender ID ni la estructura exacta del SMS de Kiosco/toDus.
- Algunas apps bancarias alternativas no notifican por SMS al receptor; no hay un remitente común que permita aceptarlas todas.
- Advertencia de BANDEC: el SMS PAGOxMOVIL dirigido al número que el pagador introduce como notificación del receptor no certifica que el dinero ya se acreditó al beneficiario. La tienda debe comprobar su propio saldo/últimas operaciones o recibir una alerta bancaria de abono real.

Informe detallado y fuentes: `tools/cubacel-automation/cuba-cup-payment-notifications-research-2026-12-25.md`.

### Cambios preventivos en la rama de investigación

- Creada rama `feature/bandec-bank-ledger-verification` desde `b766030575c150e16332e2e6fb522984a3052c55`, para revisión antes de integrarla en `feature/ete-cubacel-backend-v1`.
- Migración nueva `20261225013825_hold_transfer_cup_for_bank_ledger_verification.sql`: mantiene los eventos PAGOxMOVIL en `pending`, con motivo `awaiting_independent_bank_ledger_credit_confirmation`. No los marca como `matched`, no escribe `credit_verified_at`, no confirma órdenes ni despacha a Central One.
- Prueba de regresión añadida para garantizar que el aviso PAGOxMOVIL no sea suficiente para confirmar el abono bancario.
- README Android actualizado para distinguir Transfermóvil, EnZona, Kiosco Bandec y toDus, y para registrar que el parser EnZona y el parser del aviso bancario están pendientes de muestras.
- Esta migración todavía **no se ha aplicado a staging**. Primero debe pasar CI y revisión SQL, luego se aplicará solo a staging. Producción no se toca.

### CI y APK diagnóstico más recientes

- Workflow run `51696242495`, commit de origen `b766030575c150e16332e2e6fb522984a3052c55`: los tres jobs terminaron SUCCESS (parser/conciliación, validación Deno de APIs y Android).
- Las pruebas Android `testDebugUnitTest` y la compilación `assembleDebug` terminaron con BUILD SUCCESSFUL.
- Artefacto CI `17812139802`, ZIP `lector-etecsa-diagnostico`, SHA-256 del ZIP `00c39f0394bf4e973c6d7ebf6d727ca1798ac32ad22fd788aeb5eca7be9aff19`.
- APK extraído y verificado en el entorno de trabajo: `/mnt/data/lector-etecsa-run146/app-debug.apk`, tamaño 2,983,803 bytes, SHA-256 `4198700c5feacb21d2d3c25aef7351b9a9a8f2d6a2e97a6ef5e7ef145f5de0d9`.
- APK 0.4.0 de diagnóstico, no release firmado. Todavía no probado físicamente en el Redmi Note 13.

### Límites y pendientes

1. Recibir muestras legítimas de EnZona y Kiosco Bandec/toDus para identificar sender ID, estructura, referencias y campos.
2. Implementar el evento independiente `bank_ledger_credit` y la conciliación del libro bancario, con idempotencia y asociación de un solo pedido más antiguo.
3. Ejecutar los tests de integración PostgreSQL y Deno para la migración nueva, aplicarla después únicamente a staging y comprobar que PAGOxMOVIL permanece pendiente.
4. Probar físicamente el lector en el Redmi Note 13 con notificaciones legítimas, sin crear transferencias artificiales.
5. Mantener `main` en `80cd3578ab8404840977cbbf57b28cd2ea577c96`; no hay despliegue en producción ni operaciones reales.


### Actualización de lector EnZona y CI del PR #147

- Se añadió detección estricta del título/remitente `EnZona` en el listener Android. Solo actualiza un estado diagnóstico `aviso_enzona_detectado_revision_muestra`; no guarda el cuerpo, no crea evento CUP, no confirma pago ni llama a Central One.
- Prueba Node de regresión añadida para confirmar que el bloque diagnóstico no invoca almacenamiento/cola ni confirmación.
- README e informe de investigación aclaran que el parser completo de EnZona y el de la notificación bancaria Kiosco/toDus siguen pendientes de muestras legítimas.
- PR #147 sigue abierto contra `feature/ete-cubacel-backend-v1`, nunca `main`: https://github.com/TiendaElCastillo/tiendaelcastillo.github.io/pull/147
- HEAD más reciente al registrar esta nota: `004b1ea570999a5b1624518c98fd1bd76beb0c34`.
- CI del HEAD más reciente: pruebas de lectura/conciliación y validación Deno SUCCESS; compilación/test Android y PostgreSQL 17 aún estaban en curso al momento de la consulta. No marcar CI global como verde hasta terminar.
- Workflow previo del PR, HEAD `96ff05b706703d9875a6cbea9ea98cfd1ff5bd8e`, terminó con Android, parser/conciliación y Deno en SUCCESS; después se añadió la detección diagnóstica de EnZona y se lanzó el CI nuevo.
- La migración `20261225013825_hold_transfer_cup_for_bank_ledger_verification.sql` se encuentra creada y versionada en la rama; aún no aplicada en Supabase staging al momento de esta nota.
- Producción `main` continúa sin cambios en `80cd3578ab8404840977cbbf57b28cd2ea577c96`. No se han realizado pagos, transferencias ni recargas reales.


### Nueva vía de verificación bancaria identificada — Consulta «Últimas Operaciones»

- Transfermóvil/BANDEC documenta una segunda clase de SMS PAGOxMOVIL distinta del aviso adicional que el pagador envía al teléfono del beneficiario: cuando el titular consulta «Últimas Operaciones» desde su propia cuenta, recibe hasta diez transacciones por SMS.
- Cada registro incluye fecha, servicio (por ejemplo `TRAN`), operación `CR` (crédito) o `DB` (débito), importe, moneda CUP/USD y número único de transacción.
- Este historial puede funcionar como prueba independiente del abono si se consulta la cuenta BANDEC receptora de la tienda y se empareja la referencia exacta del aviso del pagador con una línea `TRAN/CR/CUP` del historial.
- Aún falta una muestra íntegra real del SMS que devuelve la cuenta de la tienda. El parser no se implementará por adivinación. La identidad de cuenta/dispositivo receptor debe estar vinculada y protegida.
- Hasta añadir y probar esa vía o el aviso de abono del Kiosco Bandec, la barrera de PR #147 mantiene PAGOxMOVIL en estado pendiente sin despacho.


### Verificación final de la barrera aplicada en Supabase staging — 24/12/2026 (hora de Cuba)

- Migración aplicada correctamente en `kmotmgpzmeooznyymcxl`; el historial registró versión `20261225013825`, nombre `hold_transfer_cup_for_bank_ledger_verification`.
- Archivo renombrado en GitHub a `supabase/migrations/20261225013825_hold_transfer_cup_for_bank_ledger_verification.sql`, y la prueba Node actualizada a esa ruta para que CLI y el historial de staging queden alineados.
- Verificación SQL: `transfer_cup_reconcile_event(uuid)` mantiene `SECURITY DEFINER`, `search_path` vacío, y el guard aparece antes de la consulta que selecciona el pedido. El guard está en posición 3299; la selección del pedido está en 3568; las escrituras posteriores que marcan `matched` quedan más adelante (9251).
- Verificación de flujo: los triggers activos `orders_transfer_cup_reconcile` y `transfer_cup_retry_new_account_events` llaman a las funciones internas SECURITY DEFINER, que a su vez invocan el conciliador privado. La función privada no tiene EXECUTE directo concedido a roles cliente ni a service_role, por diseño; la RPC pública `transfer_cup_ingest_event` es SECURITY DEFINER y solo service_role puede ejecutarla. `anon` y `authenticated` no tienen permiso.
- No se insertaron eventos sintéticos ni reales. La bandeja `private.transfer_cup_events` sigue en cero. No se ha hecho prueba de compra ni recarga real.
- Esta barrera queda activa solo en staging. Producción no fue modificada.
- Nota de CI: los jobs Node/Deno y PostgreSQL 17 consultados para el commit con el cambio EnZona estaban en verde; Android seguía compilando. Al renombrarse la migración y actualizar la ruta de importación del test, el CI debe volver a ejecutarse y el resultado del HEAD actual debe consultarse antes de declarar todo en verde.


### Segundo aviso PAGOxMOVIL y prueba Android adicional

- El lector ahora distingue, por título exacto `PAGOxMOVIL` y los campos `Número de Transacción` / `Últimas Operaciones`, el SMS que devuelve el historial bancario de hasta diez movimientos.
- Solo se registra el estado diagnóstico `historial_págoxmovil_detectado_revision_muestra`; el cuerpo no se guarda, no se sincroniza y no crea una acreditación.
- Se añadió prueba Kotlin para garantizar que el parser de aviso entrante de un pagador rechaza el formato de historial «Últimas Operaciones» y no lo trata como una transferencia individual.
- La prueba todavía no reemplaza una muestra real: falta comprobar el formato del SMS que recibe la cuenta BANDEC del negocio.


### Cierre PR #147 — 24/25 de diciembre de 2026

- PR #147 se fusionó con squash en `feature/ete-cubacel-backend-v1`, commit `106bba1d91ead9383babe557032e4b12fdd55f11`.
- El PR entró solo en la rama de desarrollo. `main` continúa en `80cd3578ab8404840977cbbf57b28cd2ea577c96`, sin modificación.
- Antes del merge, los cinco checks del commit `7c5d55efcba0df9995c5917b3bf1038a59a6983b` terminaron SUCCESS: parser/conciliación, APIs Deno, Android, PostgreSQL 17 y tienda/SEO.
- APK de diagnóstico obtenido del run `51704161730`, artifact `17815698770`; archivo `app-debug.apk`, tamaño 2,985,883 bytes, SHA-256 `55f67da435b0c87a2297d1e7f2f3edb9df6f26e693822c9f9f31a99252a6c1b6`. Es APK debug no release firmado; pendiente instalación/prueba física en Redmi Note 13.
- Migration de retención PAGOxMOVIL ya aplicada a Supabase staging con versión registrada `20261225013825`; verificación SQL confirmó la barrera previa al match/dispatch y los permisos de ingestión service_role.
- La rama de desarrollo ahora reconoce EnZona y «Últimas Operaciones» PAGOxMOVIL solo de forma diagnóstica, no acredita ni despacha con esos mensajes.
- El servidor conserva y devuelve el motivo `awaiting_independent_bank_ledger_credit_confirmation`; lector Android lo guarda cifrado y explica al operador que falta confirmar el abono bancario.
- Nuevo workflow post-merge `51704515454` se encontraba en cola al registrar esta nota.
- Pendiente crítico: muestra real completa del SMS de «Últimas Operaciones» consultado desde la cuenta BANDEC de la tienda y del aviso EnZona/Kiosco Bandec. No adivinar formatos ni liberar automatización CUP hasta validar crédito real.
- No se hicieron transferencias, pagos, pedidos o recargas reales. Producción no fue tocada.


## Nueva decisión del propietario — confiar en PAGOxMOVIL con revisión periódica (25/12/2026)

### Política aprobada

- El propietario confirma que, por experiencia real del negocio, los avisos entrantes PAGOxMOVIL que llegan al móvil de la tienda han coincidido con transferencias acreditadas; decide utilizarlos como señal operativa suficiente por pedido.
- Ya no será obligatorio esperar una consulta «Últimas Operaciones» ni una alerta Kiosco Bandec antes de cada recarga.
- Se mantienen las comprobaciones estrictas: aplicación SMS predeterminada, remitente/formato entrante, dispositivo emparejado y firma válida, tarjeta BANDEC destinataria exacta por hash, importe CUP idéntico al precio calculado en servidor, Nro. de Transacción único, un solo pedido elegible, captura realmente almacenada, ID de jugador validado, protección contra reutilización/duplicados y reclamación idempotente de Central One.
- El móvil del ordenante es opcional: si aparece en SMS y pedido, debe coincidir; si falta en cualquiera, no bloquea por sí solo.
- La consulta de «Últimas Operaciones» queda como auditoría manual periódica. Frecuencia recomendada: al cierre de cada día con transferencias; si el volumen es bajo, cada 2–3 días. El propietario comparará créditos TRAN/CR/CUP, importe y Nro. de Transacción con pedidos confirmados; diferencias persistentes se reclamarán a BANDEC.
- Kiosco Bandec no es necesario y no se configurará como requisito.
- EnZona se mantiene pendiente de la muestra real que el propietario enviará; no se inventará su formato.

### Implementación preparada en rama separada

- Nueva rama: feature/pagoxmovil-trust-with-periodic-audit, creada desde desarrollo HEAD e0772eda296b7f392f68868a246bb7265fd94de7.
- Nueva migración 20261225020844_trust_pagoxmovil_notice_with_periodic_audit.sql: sustituye la barrera temporal PR #147 y restaura la conciliación automática cuando el PAGOxMOVIL firmado cumple las reglas exactas y el pedido está completo. No cambia precios, catálogo, pagos USDT, Wallet ni flujo ETECSA.
- README Android y API actualizados para describir confirmación operativa por coincidencia exacta.
- Panel administrador actualizado: el estado genérico pending ahora se presenta como «Pendiente de conciliación»; matched como «Transferencia CUP confirmada · En cola de recarga».
- Informe de investigación corregido para dejar claro que la decisión del negocio es confiar en PAGOxMOVIL con auditoría periódica, no exigir Kiosco ni historial bancario previo a cada recarga.
- Procedimiento operacional añadido en tools/cubacel-automation/pagoxmovil-periodic-reconciliation-procedure.md.
- Prueba de regresión actualizada para exigir que la migración nueva restaure credit_verified_at, matched, la confirmación del pedido y las verificaciones exactas, sin conservar la barrera antigua.

### Estado / límites al momento de esta nota

- Los cambios están en la rama nueva y todavía deben pasar CI.
- La migración nueva aún no se ha aplicado en Supabase staging. Una vez que CI esté verde, se aplicará solo a staging y se verificará la función de conciliación; producción no se tocará.
- La migración de retención anterior 20261225013825 permanece en el historial. La migración nueva la supersede de forma reversible/auditable sin borrar historia.
- main debe permanecer en 80cd3578ab8404840977cbbf57b28cd2ea577c96.
- No se hicieron transferencias, pagos, compras ni recargas reales.


### Aplicación y verificación de confianza PAGOxMOVIL en staging — 25/12/2026

- La migración nueva se aplicó en Supabase staging correctamente. Supabase la registró con versión real `20261225020844`; el archivo del repositorio y la ruta del test se alinearon a `20261225020844_trust_pagoxmovil_notice_with_periodic_audit.sql`.
- La función `private.transfer_cup_reconcile_event(uuid)` de staging ya no contiene el bloqueo `awaiting_independent_bank_ledger_credit_confirmation`.
- SQL confirmó que la función conserva `SECURITY DEFINER`, `search_path` vacío, admite remitente ausente, y mantiene las comprobaciones de cuenta destinataria, importe, referencia, captura y validación del jugador antes de marcar `matched`.
- SQL confirmó escrituras de `credit_verified_at`, `status='matched'` en el evento y `status='processing'` en el pedido cuando la coincidencia exacta pasa.
- La RPC de ingestión continúa siendo ejecutable por `service_role` solamente; `anon` y `authenticated` siguen sin permiso.
- Staging permanece con cero eventos CUP y ETECSA; cero pagos o recargas reales.
- El CI del commit previo antes de renombrar el archivo terminó con los cinco jobs SUCCESS, incluidas pruebas Android y PostgreSQL 17. Tras alinear el nombre al timestamp real de staging, el nuevo CI del HEAD `58ee0e176652d991e80f5c840242fdabdc0b1c08` inició con cinco checks en cola.
- PR #148 continúa abierto hacia `feature/ete-cubacel-backend-v1`; no se fusionó todavía.
- Producción main continúa en `80cd3578ab8404840977cbbf57b28cd2ea577c96`, sin cambios ni despliegues.

## 24/25 de diciembre de 2026 — EnZona y comparación de las cuatro opciones CUP

### Cierre de PR #148

- PR #148 «Confiar en PAGOxMOVIL con conciliación exacta y auditoría periódica» pasó los cinco trabajos de CI del HEAD 16cfce58f87a56ee9a3630867906ae80509339fe.
- Workflow 51707103510: regresión de tienda/SEO y PostgreSQL 17, ambos SUCCESS.
- Workflow 51707103542: Android (pruebas y compilación APK), parser/conciliación y validación Deno, los tres SUCCESS.
- Se fusionó con squash únicamente en feature/ete-cubacel-backend-v1, commit e73ceb33173f1a88094cb6ed199141918212e50a.
- No se fusionó a main, no se desplegó en producción ni se realizaron pagos, compras o recargas reales.

### Comparación de Next Level

- Next Level enumera cuatro etiquetas para transferencia CUP: Transfermóvil, EnZona, iPhone y Bolsa MiTransfer. Se documentaron fuentes públicas y se distinguió la pasarela del dispositivo.
- Transfermóvil: cubierto en desarrollo con PAGOxMOVIL según la política aprobada en PR #148.
- EnZona: parser Android nuevo para el único patrón de referencia facilitado por el propietario. Debe mantenerse diagnóstico-only; faltan muestra auténtica completa y validación de la cuenta receptora.
- iPhone: no es una pasarela propia. El uso señalado públicamente es EnZona desde Safari, porque iPhone no es compatible con Transfermóvil.
- Bolsa MiTransfer: monedero CUP/USD distinto del saldo principal móvil; permite transferencia desde la Bolsa a tarjetas bancarias. No tenemos todavía muestra de la notificación individual que llega al teléfono de la tienda. No se automatiza ni se asume que sea SMS PAGOxMOVIL.
- El checkout puede conservar un solo método «Transferencia CUP» a la misma tarjeta; las opciones de app/dispositivo no deben duplicarse como cuatro raíles internos.

### Cambios de código iniciados en rama separada

- Rama feature/enzona-mitransfer-diagnostic-v1, creada desde el desarrollo posterior al PR #148.
- Se añadió EnzonaSmsParser.kt, estricto con el texto proporcionado: remitente EnZona, aviso entrante, importe CUP con dos decimales y referencia No. alfanumérica.
- El parser produce únicamente un DiagnosticCandidate (importe y referencia en memoria). El listener solo cambia un estado diagnóstico local; no escribe en CubacelLocalStore, no sincroniza, no crea evento CUP y no llama al servidor ni a Central One.
- Se añadieron pruebas Kotlin para el texto de referencia, remitente incorrecto, mensajes salientes, moneda incorrecta, importe inválido, campos ausentes y texto extra.
- Prueba Node protege que el bloque EnZona del listener no use almacenamiento/cola/confirmación y que el parser no tenga campos de evento/autoridad de pago.
- README Android e investigación comparativa se están completando en esta rama. No necesita una migración Supabase mientras sea solo diagnóstico.
- Pendiente de CI de esta rama y de prueba física en el Redmi Note 13 con avisos reales.
- No se efectuaron pagos ni recargas de prueba. Producción sigue fuera del alcance.

## Cierre de comparación CUP y diagnóstico EnZona — 25/12/2026

Esta nota actualiza el estado de los PR y workflows descritos en los registros de progreso anteriores.

- PR #148 se fusionó con squash en esta rama de desarrollo: e73ceb33173f1a88094cb6ed199141918212e50a.
- PR #149 se fusionó con squash en esta rama de desarrollo: 678c7ed01d8af2da18607fd1c6cc377579a3bd82. PR: https://github.com/TiendaElCastillo/tiendaelcastillo.github.io/pull/149.
- PR #149 terminó con los checks en verde: workflows 51709558180 y 51709563379 finalizaron con pruebas de lectura/conciliación, validación Deno, pruebas unitarias Android y compilación APK SUCCESS; workflow 51709563360 finalizó con tienda/SEO y PostgreSQL 17 SUCCESS.
- El parser EnZona reconoce localmente el patrón facilitado por el propietario, pero continúa siendo diagnóstico-only. No hay cuenta receptora, fecha o identidad del ordenante en esa muestra; no crea eventos, no sincroniza y no autoriza compras.
- iPhone se considera escenario de acceso a EnZona desde Safari, no una pasarela separada.
- Bolsa MiTransfer es un monedero CUP/USD que puede transferir a tarjetas bancarias. La automatización particular permanece pendiente de una muestra real del SMS/aviso que recibe el comercio. No se supone que sea PAGOxMOVIL hasta comprobarlo.
- No se añadió migración ni se insertaron eventos en Supabase por PR #149. No hubo operaciones financieras reales.
- Verificación de ramas después de las fusiones: desarrollo feature/ete-cubacel-backend-v1 = 678c7ed01d8af2da18607fd1c6cc377579a3bd82; producción main = 80cd3578ab8404840977cbbf57b28cd2ea577c96, sin modificación.
- Pendiente: prueba física del APK en Redmi Note 13 con notificaciones reales; muestra íntegra y confirmada de EnZona; muestra de aviso individual de MiTransfer. No activar confirmación automática de estos dos últimos métodos antes de validar remitente, estructura, cuenta receptora, importe y referencia.

## Auditoría teórica y correcciones de fiabilidad — 25/12/2026

### Hallazgos de staging y correcciones

- Android CubacelSyncWorker rechazaba permanentemente cualquier HTTP 4xx, incluidos 408, 425 y 429. PR #150 añadió HttpRetryPolicy: 408/425/429 y 5xx se conservan para reintento WorkManager; los 4xx permanentes siguen rechazándose/revisándose.
- La huella estable PAGOxMOVIL no incluye importe/fecha para poder deduplicar reavisos cuyo timestamp de Android cambia. La ingestión SQL anterior devolvía el estado ya guardado ante conflicto por huella/referencia sin comparar el payload repetido. PR #150 ahora compara remitente, importe, moneda CUP, cuenta hash, últimos cuatro, referencia, fecha de operación y compatibilidad del teléfono cuando ambos avisos lo incluyen. Si no coincide todo, devuelve conflict, credit_verified=false y registra auditoría; una repetición exacta sigue idempotente. Si el evento coincidente sigue pending, vuelve a intentar conciliación.
- La restricción private.transfer_cup_events_status_check solo permitía estados históricos y omitía matched y manual_review_recipient_mismatch, que sí escribía el conciliador. Nueva migración permite esos dos estados y conserva los anteriores.
- Se comprobó la tabla ETECSA por separado: su restricción de estados ya incluye matched y no presenta este problema.

### Migraciones solo en staging

- 20261225024606_harden_pagoxmovil_duplicate_payload_matching
- 20261225024930_allow_active_transfer_cup_reconciliation_states

Las migraciones están incluidas en PR #150 para mantener código y esquema sincronizados; staging es el único proyecto donde se aplicaron durante esta auditoría.

### Simulación SQL sintética, reversible

- Se ejecutó public.transfer_cup_ingest_event con dispositivos/cuenta/eventos sintéticos dentro de una transacción que terminó en ROLLBACK.
- Misma cuenta y referencia con importe alterado devolvió conflict, duplicate=true, credit_verified=false.
- Reaviso idéntico devolvió matched, duplicate=true, credit_verified=true.
- Reaviso sin teléfono se aceptó como duplicado compatible porque el otro aviso lo contenía y el resto de datos coincidía.
- Se comprobó que la simulación no dejó más de un evento.
- Después del rollback: cero filas en private.transfer_cup_events, private.ete_cubacel_events, private.ete_cubacel_devices y private.transfer_cup_recipient_accounts.
- SQL posterior confirmó la nueva restricción con los nueve estados previstos.

### Edge Function y permisos

- ete-cubacel-api se desplegó solo en staging, versión 6, para igualar el código de desarrollo. verify_jwt=false se conservó como estaba; la API autentica la asociación del dispositivo, firma y nonce de cada evento.
- transfer_cup_ingest_event y claim_central_one_transfer_cup_order mantienen SECURITY DEFINER, search_path vacío y ejecución solo para service_role; anon y authenticated no tienen EXECUTE.
- Las funciones privadas de conciliación siguen cerradas a roles cliente.
- No se desplegó central-one-order ni hay cron.job en staging. Sin credenciales de proveedor aisladas, no se probó despacho completo ni se llamó a Central One.

### PR #150 y resultados

- PR #150 se fusionó con squash solo en feature/ete-cubacel-backend-v1, commit 26022bba2eb8ebb8d0ddfed87ec4b5d7154fa305.
- PR HEAD e1ac15ad112d793094a4552493dda3846c099d52: workflows 51712255351 y 51712255434 terminaron SUCCESS en lectura/conciliación, APIs Deno, Android (pruebas y APK), PostgreSQL 17 y tienda/SEO.
- Workflow posterior al merge en dev 51712567640: lectura/conciliación y APIs Deno SUCCESS; Android seguía ejecutando pruebas unitarias en la última consulta, sin fallos reportados.
- La main productiva se verificó después de la fusión y continúa en 80cd3578ab8404840977cbbf57b28cd2ea577c96.

### Otras observaciones no bloqueantes

- Supabase Advisor continúa mostrando dos índices únicos idénticos en public.orders: orders_payment_confirmation_transfer_event_id_uidx y orders_payment_confirmation_transfer_event_unique. Mantener uno y retirar el duplicado requiere una migración de limpieza separada; no afecta al flujo actual.
- auth_leaked_password_protection sigue desactivada en staging. No se cambió porque es una decisión de autenticación independiente y puede afectar al acceso/registro.
- Sigue pendiente la prueba física del APK en Redmi Note 13, así como muestras reales de EnZona y Bolsa MiTransfer. Staging no contiene pagos ni órdenes de prueba y no se hicieron operaciones financieras.
- No se modificó producción, precios, checkout, Wallet ni USDT.
