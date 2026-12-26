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


## Cierre de hardening y verificación final (25-12-2026)

### Entrega y CI
- HEAD verificado antes de esta actualización documental: 8a349f0c80f4393add477b382fd54324c4715877.
- PR #151 continúa en borrador y apunta solamente a feature/ete-cubacel-backend-v1.
- Workflow del lector 51834224395: SUCCESS en parser/conciliación, verificación de tipos Edge, pruebas unitarias Android y compilación/artefacto APK diagnóstico.
- Workflow de tienda 51834224390: SUCCESS en pruebas de checkout, tienda, SEO, promociones y PostgreSQL 17.
- La última modificación de interfaz corrige el texto vacío de los filtros administrativos para que muestre Transfermóvil, EnZona, Hipone o MiTransfer según el filtro seleccionado.
- main sigue en 80cd3578ab8404840977cbbf57b28cd2ea577c96; no se ha tocado producción.

### Pruebas SQL adicionales en staging
- Aislamiento de submétodos: cuatro pedidos sintéticos con el mismo importe/referencia; el aviso EnZona confirmó únicamente el pedido EnZona. Transfermóvil, MiTransfer e Hipone permanecieron sin confirmar.
- RPC real de checkout: preparar comprobante, crear objeto de Storage y crear pedido. EnZona generó el pedido con snapshot correcto de juego, paquete, precio, origen directo, región, jugador validado y comprobante; Hipone fue rechazado cuando no estaba configurado.
- Claim de Central One: primer claim devolvió claimed y guardó una clave de idempotencia; el segundo devolvió in_progress. No se creó ID de proveedor ni se llamó a Central One.
- Todas estas pruebas fueron transaccionales y terminaron con ROLLBACK.
- Recuento posterior: 0 eventos EnZona, 0 dispositivos sintéticos, 0 nonces, 0 auditorías EnZona, 0 validaciones, 0 borradores de comprobante y 0 objetos payment-proofs de prueba. Los 5 pedidos preexistentes en staging se conservaron.
- Permisos verificados: ingesta EnZona y claim denegados a anon y authenticated, concedidos solo a service_role; el helper privado de envío de comprobantes no es ejecutable por roles de cliente ni por service_role; los RPC públicos de preparación/creación son ejecutables por authenticated.

### Staging y despliegue
- Migraciones CUP/EnZona y endurecimiento del pedido directo aplicados solo a kmotmgpzmeooznyymcxl.
- ete-cubacel-api de staging permanece activa en versión 7; el contenido desplegado coincide byte a byte con el código de la rama e incluye sync_enzona_event.
- No se desplegó central-one-order en staging ni se habilitó un cron: staging no tiene pg_cron/pg_net instalados ni credenciales aisladas de Central One. Por tanto, el código de la cola EnZona está en la rama, pero no se ha demostrado despacho automático real de extremo a extremo.
- No se guardó token productivo en Vault ni se configuró un secreto de proveedor.

### Pendientes reales antes de habilitar clientes
1. Probar en el Redmi Note 13 un aviso EnZona recibido por la aplicación SMS predeterminada. Si llega como notificación propia de la app EnZona, revisar y validar ese paquete real antes de ampliar el lector.
2. Probar el flujo completo de despacho en staging cuando exista un entorno aislado y credenciales no productivas de Central One.
3. Recibir el aviso real de Bolsa MiTransfer; mantener MiTransfer e Hipone en revisión manual hasta validar sus formatos y preparar sus instrucciones receptoras.
4. Revisar y aprobar PR #151 antes de integrarla a la rama base de desarrollo. No fusionar a main sin autorización expresa.

No se han realizado transferencias, compras ni recargas reales.


## Selector CUP con iconos y validación de datos receptores (25-12-2026)

### Presentación de los métodos
- El checkout muestra un distintivo local al lado de cada uno de los cuatro submétodos y marca la opción seleccionada con estado visual y aria-pressed.
- Los iconos SVG se mantienen en assets/payment-logos/ para no depender de un host externo. Transfermóvil usa una reproducción vectorial del símbolo publicado por ETECSA. EnZona y Bolsa MiTransfer tienen reproducciones locales basadas en referencias gráficas públicas de sus titulares. No se incorporaron los binarios originales descargados.
- Fuentes de referencia registradas en assets/payment-logos/README.md: ficha oficial ETECSA de Transfermóvil y su imagen; página oficial ETECSA de Bolsa MiTransfer; canal oficial @EnZonaBX y su publicación de descarga en Apklis.
- Hipone continúa con hipone-placeholder.svg, un marcador neutro y no un logo oficial. No se halló una fuente fiable para descargar su identidad gráfica; no presentarlo como oficial.
- Ajuste visual: el contenedor del logo de checkout queda en 42 px (40 px en móviles pequeños); el historial del cliente alinea icono y nombre. brand-identity.css?v=3 está en la precarga offline y la caché subió a shell-v234.

### Checkout y protección de pedidos
- isTransferCupSubmethodReady no habilita Transfermóvil sin cuenta/tarjeta receptora y móvil cubano de confirmación; MiTransfer requiere teléfono cubano receptor válido. EnZona e Hipone requieren que su configuración esté activa y tenga instrucciones no vacías.
- El parser de Transfermóvil también reconoce la etiqueta “Tarjeta de prueba” utilizada por el staging, sin confundirla con el móvil del remitente.
- Nueva migración 20261225194953_require_valid_cup_receiver_details.sql, aplicada exclusivamente a Supabase de pruebas kmotmgpzmeooznyymcxl. Actualiza las RPC de 10 argumentos (submétodo explícito) y de 9 argumentos (compatibilidad antigua de Transfermóvil) para exigir en servidor la tarjeta/cuenta y móvil receptor correctos; MiTransfer debe tener número receptor cubano válido. Esto evita confiar solo en la interfaz.
- Verificación de configuración de staging: solo la fila Transferencia CUP está activa y usa instrucciones rotuladas como entorno de prueba; no contiene datos productivos. No existen filas activas configuradas para EnZona, Bolsa MiTransfer o Hipone, por lo que esos tres botones permanecen deshabilitados. No se activó ningún método.
- Prueba nueva en tests/admin-orders-panel.test.cjs: las cuatro opciones pasan la validación con fixtures configurados; Transfermóvil falla si falta tarjeta/cuenta o móvil; MiTransfer falla con móvil no cubano; un método desactivado falla. También se prueba que los iconos/estilos estén alineados y se precarguen offline.
- CI del commit de código 086abe2bdfe11e44f9bba77d3f8884cba219ea48: workflow tienda 51839812389 terminó exitosamente en pruebas de tienda/SEO/promociones y PostgreSQL 17. Workflow del lector 51839812404 terminó con éxito en sus tres jobs: conciliación, validación de APIs y compilación del APK diagnóstico.
- La simulación anterior de RPC en staging probó un pedido EnZona sintético y rechazo de Hipone sin configuración; los cuatro métodos se prueban a nivel de checkout con configuraciones ficticias. No significa que las cuatro vías estén listas para clientes: el staging actual solo tiene Transfermóvil configurado, y EnZona aún necesita validación física de notificación y despacho aislado de Central One.

### Presentación administrativa
- Cada pedido muestra en el resumen colapsado el importe, cliente, juego/paquete, ID/nombre del jugador y el icono/nombre del submétodo con su tipo de revisión (PAGOxMOVIL, conciliación EnZona o revisión manual).
- Al desplegar se ven los detalles del pedido, teléfono de origen cuando aplica, referencia, comprobante y acciones de revisar/autorizar/rechazar según las protecciones existentes.
- Los filtros administrativos separan Transfermóvil, EnZona, Hipone y MiTransfer. El historial del cliente también conserva el icono y el método registrado. Los pedidos históricos sin submétodo siguen como “método no especificado”.

### Límites y pendientes
1. Los tres recursos locales de marcas son reproducciones vectoriales, no ficheros oficiales descargados; el entorno de trabajo no pudo transferir los originales a GitHub. Hipone requiere que el titular confirme una fuente oficial o facilite su logo.
2. Instalar y comprobar físicamente en el Redmi Note 13 que una notificación real de EnZona sea recibida desde la aplicación SMS predeterminada.
3. Configurar instrucciones receptoras reales de EnZona, MiTransfer e Hipone solo cuando el propietario las confirme; mantener MiTransfer e Hipone en revisión manual.
4. Probar el despacho Central One contra credenciales aisladas no productivas antes de afirmar que el ciclo automático está completo.
5. PR #151 continúa en Draft, base feature/ete-cubacel-backend-v1. No fusionar ni desplegar a producción sin autorización explícita.
6. main y Supabase productivo permanecen intactos. No se hicieron pagos, compras ni recargas reales.


### Cierre final de CI para el selector CUP (25-12-2026)
- Workflow de tienda 51839812389: ambos jobs SUCCESS.
- Workflow del lector 51839812404: los tres jobs SUCCESS, incluida la compilación del APK de diagnóstico.
- La última cabecera de código revisada fue 086abe2bdfe11e44f9bba77d3f8884cba219ea48; después solo se añadieron documentación y bitácora. El PR #151 continúa Draft.


## 26-12-2026 — EnZona retenido hasta verificar el abono bancario

- Investigación de elTOQUE (artículo publicado y actualizado el 24-02-2025): el teléfono que recibe la notificación EnZona puede ser el de un trabajador y no necesariamente el titular de la cuenta; el SMS expresa el importe entrante y luego se recomienda contrastarlo con las últimas operaciones de la cuenta. Fuente: https://eltoque.com/como-evitar-estafas-mediante-pagos-electronicos-a-negocios-privados-en-cuba
- El ejemplo SMS conocido de EnZona contiene remitente, importe y referencia, pero no tarjeta/cuenta destino. Por tanto, a diferencia de PAGOxMOVIL, no podemos comparar desde el aviso el beneficiario con la tarjeta receptora de la tienda.
- Se añadió la migración `20261226020334_hold_enzona_until_bank_credit_verification.sql` en la rama de desarrollo. Staging recibió la misma migración como `hold_enzona_until_bank_credit_verification`.
- `private.enzona_cup_reconcile_event` ahora conserva el evento pendiente con `awaiting_independent_bank_credit_confirmation`; no asigna el pedido ni lo mueve a `processing`.
- `public.claim_central_one_enzona_order` devuelve un bloqueo explícito `enzona_bank_credit_not_verified`, como defensa adicional.
- La función `central-one-order` deja pausado el despacho automático de EnZona. Cubacel, Transfermóvil y compras con Coronas mantienen sus rutas independientes.
- El lector continúa detectando, firmando y sincronizando el aviso EnZona; la interfaz y README aclaran que el evento no autoriza una recarga.
- Resultado de seguridad esperado: un SMS EnZona puede quedar registrado para revisión, pero no dispara ni reserva una compra de Central One.
- Pendiente para reactivar la automatización EnZona: conseguir una señal independiente y verificable del abono a la cuenta beneficiaria (por ejemplo, un aviso bancario que identifique el crédito o consulta bancaria autenticada). No activar EnZona automático basándose solo en importe + referencia.
- PR #151 sigue en Draft; esta corrección permanece en la rama feature, no en `main`. No se desplegó nada en producción ni se hicieron pagos reales.


## 26-12-2026 — endurecimiento adicional y alineación del historial de Supabase

### Bloqueo EnZona
- La conciliación EnZona queda en `pending` con motivo `awaiting_independent_bank_credit_confirmation`; no asigna pedido, no acredita y no despacha a Central One.
- La función de reclamación `public.claim_central_one_enzona_order` devuelve el bloqueo `enzona_bank_credit_not_verified`.
- El worker programado `central-one-order` deja en pausa la cola EnZona (`paused: true`) hasta que exista una señal independiente del crédito a la cuenta beneficiaria.
- Migración aplicada solo a staging y alineada con su historial: `20261226020334_hold_enzona_until_bank_credit_verification`.
- El lector conserva la notificación EnZona normalizada, cifrada y firmada; el texto de la aplicación ya advierte que no autoriza un pago.

### Coincidencias ambiguas: no elegir el pedido más antiguo
- Auditoría en staging detectó que las funciones ETECSA y PAGOxMOVIL contaban los pedidos candidatos, pero cuando había más de uno seleccionaban el más antiguo. Eso contradice el requisito de no adivinar qué pedido se quiso pagar.
- Nueva migración aplicada en staging: `20261226020809_fail_closed_on_ambiguous_payment_matches`.
- ETECSA y Transfermóvil ahora marcan el evento `ambiguous`, motivo `multiple_exact_orders`, registran auditoría y devuelven `credit_verified=false` cuando hay más de un pedido candidato. No modifican el estado de ningún pedido ni despachan a Central One.
- Los helpers Node `findUniqueMobileOrderMatch` y `findUniqueTransferCupOrderMatch` reproducen la misma regla.
- Las pruebas sustituyen las expectativas antiguas de “seleccionar el más antiguo” por revisión ambigua; se conserva la espera cuando existe un solo pedido que todavía necesita captura o validación del jugador.
- Verificación SQL en staging: ambas funciones contienen el guard de ambigüedad; ninguna conserva `oldest_created_order_selected`. Conteos siguen en cero: eventos ETECSA/CUP/EnZona, dispositivos y cuentas receptoras.

### Token del sincronizador Central One
- Hallazgo anterior en staging: `private.is_central_one_sync_token_valid(text)` comparaba con el literal público `development-test-only`. No se debe desplegar ni reutilizar.
- La extensión Supabase Vault está disponible en staging. Nueva migración aplicada: `20261226021156_move_central_one_sync_token_to_vault`.
- La migración genera dentro de Postgres un token aleatorio de 256 bits, lo guarda cifrado en Vault bajo el nombre `central_one_sync_token` y cambia la función privada para comparar contra `vault.decrypted_secrets`. El valor del secreto no se guarda en GitHub ni en esta documentación.
- La función pública `authorize_central_one_sync` sigue siendo una puerta booleana invocable con rol `anon`; requiere conocer el token aleatorio de 256 bits. El advisor de Supabase seguirá avisando de `SECURITY DEFINER` público por diseño. La función privada no se puede ejecutar directamente por `anon` ni `authenticated`.
- Verificación staging: el nuevo secreto existe; la puerta autoriza el secreto guardado; rechaza el token fijo antiguo y el token vacío. No se desplegó `central-one-sync` y todavía no hay cron/pg_net configurado.

### Limpieza del índice duplicado
- Supabase detectó dos índices UNIQUE idénticos en `public.orders(payment_confirmation_transfer_event_id)`, con la condición `IS NOT NULL`.
- Se conserva `orders_payment_confirmation_transfer_event_id_uidx`, definido por la migración original BANDEC.
- Se eliminó únicamente el índice redundante `orders_payment_confirmation_transfer_event_unique`; no se modificaron filas ni restricciones.
- Migración staging: `20261226021223_remove_duplicate_transfer_event_order_index`.
- Verificación SQL: queda un solo índice, `orders_payment_confirmation_transfer_event_id_uidx`.

### Otros avisos aún abiertos
- El advisor de seguridad sigue mostrando la puerta RPC Central One como función pública SECURITY DEFINER; ahora valida contra un token secreto Vault de alta entropía, no contra un literal. Mantener anotado el diseño y valorar endurecimiento adicional antes de desplegar el programador.
- Supabase Auth mantiene desactivada la protección contra contraseñas filtradas; cambiar esta configuración exige el panel Auth de Supabase y no se ha tocado.
- Hay 16 avisos RLS sin política: 15 tablas están en esquema privado y sin acceso directo de `anon`; no crear políticas para silenciar el aviso. `public.player_id_validations` también aparece sin política y requiere revisar privilegios/uso de la tabla antes de alterar su modelo.
- El advisor de rendimiento informa 20 claves foráneas sin índice y 29 índices sin uso (staging tiene casi cero datos). Revisar selectivamente, no borrar índices por conteos de uso en vacío.
- El aviso de índices duplicados ya desapareció tras la migración anterior.
- Las versiones de migración de staging se usan como prefijo de los archivos SQL del branch. En cada futura migración aplicada mediante Supabase MCP, consultar `list_migrations` y alinear la ruta de origen para evitar divergencias entre Git y el historial remoto.

### Límite operativo
- Staging aún no tiene desplegadas las funciones Central One del branch (`central-one-order` y `central-one-sync`), programación `pg_cron/pg_net` ni credenciales aisladas del proveedor. Por tanto no se probó despacho real ni se invocó Central One.
- No hay dispositivos emparejados, cuentas receptoras ni eventos reales/sintéticos persistentes en las bandejas después de las transacciones de prueba.
- No se hicieron pagos, compras ni recargas reales. Producción (`main` y proyecto Supabase `kfllglkfncebpknnugnx`) permanece sin cambios.


## 26-12-2026 — aislar PAGOxMOVIL a Transfermóvil

- Auditoría de la función instalada en staging `private.transfer_cup_reconcile_event(uuid)` reveló que la consulta de candidatos filtraba por `payment_method='Transferencia CUP'` y `payment_source='direct'`, pero no comprobaba `payment_submethod`.
- Riesgo: si coincidían importe, referencia, teléfono y ventana temporal, un aviso PAGOxMOVIL podía considerar como candidato un pedido EnZona, MiTransfer o Hipone.
- Nueva migración de staging: `20261226022040_isolate_pagoxmovil_to_transfermovil_submethod`.
- La consulta de candidatos y la verificación final ahora requieren `coalesce(payment_submethod,'transfermovil')='transfermovil'`. El NULL histórico conserva la compatibilidad legacy como Transfermóvil, que es también el comentario actual de la columna `public.orders.payment_submethod`.
- El helper `findUniqueTransferCupOrderMatch` usa la misma regla.
- Pruebas Node añadidas: un pedido explícito Transfermóvil puede ser único candidato; EnZona/MiTransfer/Hipone se excluyen; un grupo mixto de métodos solo conserva como candidatos Transfermóvil y NULL legacy; si quedan dos candidatos Transfermóvil, se devuelve `ambiguous`.
- Verificación SQL directa staging: el filtro de submétodo aparece en la consulta de candidatos y el guard de elegibilidad aparece antes de confirmar. No se modificaron pedidos en la verificación.
- El listado de staging muestra cinco filas históricas de test del 23-11-2026 con nombres ficticios ("Diamantes ficticios", "Pedido pendiente de prueba", "Pedido fallido de prueba", etc.). No tienen payment_method, payment_source, price ni proof_path. No corresponden a pagos de la automatización actual. Se conservaron; no se borraron. ETECSA, PAGOxMOVIL y EnZona event ledgers continúan en cero.
- PR #151 se mantiene Draft y el cambio permanece en desarrollo/staging. No se modificó main ni Supabase de producción.


## 26-12-2026 — Cubacel: limitar candidatos a pedidos abiertos no consumidos

- Auditoría adicional detectó que la búsqueda ETECSA contaba también pedidos ya confirmados/entregados cuando compartían importe y teléfono dentro de la ventana de 60 minutos. Eso podía dejar un nuevo SMS legítimo en conflicto con una compra previa ya terminada.
- Nueva migración aplicada solo a staging: `20261226023309_scope_ete_candidates_to_open_unconsumed_orders y 20261226023340_scope_ete_candidates_to_open_unconsumed_orders`.
- El chequeo de coincidencias previas evita reutilizar un SMS que ya se usó para confirmar un pedido después de que llegó la notificación (o cuando la fecha de consumo no es verificable).
- La consulta de candidatos solo cuenta pedidos `pending` o `payment_review`, con todos los marcadores de pago/claim/orden Central One vacíos y `central_one_status='not_submitted'`.
- Un pedido antiguo completado antes de la hora del SMS queda fuera y no bloquea otra compra legítima posterior del mismo teléfono/importe.
- Los pedidos abiertos múltiples siguen produciendo `ambiguous`; un pedido pendiente sin captura sigue esperando la prueba, sin saltar a otro.
- El helper `findUniqueMobileOrderMatch` y sus pruebas se alinean con esta regla. Se añadieron casos de: compra anterior completada que no bloquea un nuevo pedido; confirmación posterior al SMS que sí bloquea la reutilización; y verificación estática del SQL.
- Verificación SQL staging: filtro de estados abiertos presente, marcadores de consumo nulos, guard de notificación previamente consumida presente. Conteos de eventos ETECSA/CUP/EnZona y dispositivos continúan en cero.
- Supabase confirma que `public.orders.central_one_status` tiene DEFAULT `'not_submitted'` y NOT NULL, por lo que nuevos pedidos reciben el estado esperado.
- Producción no se modificó; el cambio permanece en la rama feature/PR #151.


## CI completo en verde — HEAD `5011175a16a99b5e3ff7f466e675d09f0285b78f` (26-12-2026)

- PR #151 permanece `open / Draft`, base `feature/ete-cubacel-backend-v1`, head `feature/cup-submethods-enzona-hipone`.
- Workflow tienda #51884725112: SUCCESS. Jobs PostgreSQL 17 y pruebas tienda/SEO/promociones completados.
- Workflow lector #51884725121: SUCCESS. Jobs parser/conciliación Node, validación Deno de APIs/Edge Functions, JUnit de parsers Android y build del APK diagnóstico completados.
- Artefacto: `lector-etecsa-diagnostico`, Artifact ID `17887476987`, tamaño 2,908,223 bytes. Hash SHA-256 del ZIP de artefacto: `c9b5c492daddfeed617d445756b465f0ce40645b5c55ed7cadff048e5787f753`. Este hash corresponde al archivo ZIP subido a Actions, no al APK individual.
- El APK sigue siendo debug/diagnóstico no firmado con una clave release persistente. No distribuir ni confundir con release final.
- Resultado: las pruebas automáticas para este HEAD pasaron; siguen pendientes validación física Redmi Note 13, staging Central One aislado, scheduler real y evidencias auténticas de métodos que aún no se automatizan.


## 26-12-2026 — corrección de sello temporal y alineación del historial remoto

- La revisión fina detectó que la detección de un evento ya consumido usaba `coalesce(payment_confirmed_at, paid_at, central_one_submitted_at)`, es decir, el primer timestamp disponible. Si `paid_at` era anterior al SMS pero `central_one_submitted_at` era posterior, el código podía no detectar la reutilización.
- La guarda ahora compara el mayor de los tres timestamps con `greatest(payment_confirmed_at, paid_at, central_one_submitted_at)`. Si no hay ningún timestamp verificable pero existen marcadores de consumo, se falla de forma cerrada.
- El helper Node hace la misma comparación con el máximo de todos los timestamps presentes.
- Prueba añadida: `paid_at` anterior al SMS y `central_one_submitted_at` posterior => `conflict_with_confirmed_order`, sin reasignar el evento.
- Historial real de staging: la función ETECSA se aplicó inicialmente en 2 versiones del mismo nombre de migración (`20261226023309` y `20261226023340`); la segunda contiene el filtro de candidatos y la condición temporal refinada. Luego se aplicó `20261226024041_fix_ete_latest_consumption_timestamp` como corrección explícita adicional.
- Se alinearon los nombres de archivo del branch con el historial registrado. Archivos finales: `20261226023309_scope_ete_candidates_to_open_unconsumed_orders.sql`, `20261226023340_scope_ete_candidates_to_open_unconsumed_orders.sql` y `20261226024041_fix_ete_latest_consumption_timestamp.sql`. Los nombres temporales con prefijos `20261226023000` y `20261226023140` se eliminaron del branch.
- Las pruebas ahora importan la versión exacta de staging y verifican el predicado `greatest`.
- El CI verde previo de HEAD `5011175a16a99b5e3ff7f466e675d09f0285b78f` no cubre esta última alineación de nombres/imports y la prueba de timestamps mixtos. Se debe ejecutar de nuevo con el último HEAD antes de cerrar PR #151.
