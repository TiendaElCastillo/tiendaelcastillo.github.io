# Preparación de salida a producción — lector y automatización de pagos

**Corte:** 27-12-2026  
**Estado general:** candidato avanzado en desarrollo; todavía no autorizado ni preparado para abrir pagos automáticos reales.  
**Regla de despliegue:** staging primero. No fusionar ni desplegar a producción sin autorización expresa.

## 1. Estado verificado

| Área | Estado | Evidencia / observación |
|---|---|---|
| PR de pagos | En desarrollo, Draft | PR #151; base `feature/ete-cubacel-backend-v1`; cabeza `59975e4` al corte inicial de esta preparación. |
| Pruebas de tienda y migraciones | Aprobadas | GitHub Actions run #779, CI SUCCESS. |
| Lector Android | Compila y pasa pruebas automatizadas | GitHub Actions run #417; pruebas del parser/conciliación, validación Deno y build APK SUCCESS. |
| APK diagnóstico | Generado | Versión 0.5.0, artefacto Actions ID `17984920622`; APK SHA-256 `c60c5fd494191e3489ec7fd159c3487efd2deb773d3f8b7716ede6092e58c25b`. |
| Proyecto destino del APK | Staging exclusivamente | URL `https://kmotmgpzmeooznyymcxl.supabase.co`; el APK no contiene `service_role` ni credenciales Central One. |
| Detección de Mensajes | Mejora implementada, falta prueba física | 0.5.0 intenta primero `Telephony.Sms.getDefaultSmsPackage()` y luego el manejador predeterminado `smsto:` con `MATCH_DEFAULT_ONLY`. Hay pruebas unitarias para el fallback y para rechazar resolver/chooser. |
| Redmi Note 13 | Pendiente | La captura del propietario muestra 0.4.0, acceso a notificaciones pendiente y dispositivo no emparejado. No constituye una prueba de 0.5.0. |
| API de emparejamiento del lector | Activa en staging | `ete-cubacel-api`, versión 7. |
| Funciones Central One en staging | No disponibles | No aparecen `central-one-order` ni `central-one-sync` en el listado de Edge Functions de staging. No existe un sandbox del proveedor confirmado. |
| Migraciones nuevas | Aplicadas solo a staging | Incluye los cinco cambios recientes de permisos, reembolsos, submétodo Banca Remota y RPC de referidos. |
| Producción | Sin cambios | La PR no está fusionada; las migraciones candidatas no se han aplicado y no se ha ejecutado ninguna recarga real en esta preparación. |
| Firma Android release | Pendiente | El APK de Actions es debug y no tiene clave persistente de distribución. |
| Perfiles Android staging/producción | Pendiente | El `build.gradle.kts` actual fija URL y publishable key de staging; no ofrece todavía un perfil de producción separado y protegido. |

## 2. Diagnóstico de la captura del Redmi

La pantalla muestra tres controles diferentes, que no deben confundirse:

1. **Aplicación SMS predeterminada:** debe seguir siendo la app Mensajes del teléfono. El lector no debe convertirse en la aplicación SMS predeterminada.
2. **Acceso a notificaciones:** permiso independiente que permite que Android entregue al lector las notificaciones que publica Mensajes.
3. **Servicio lector conectado:** estado que Android comunica al conectar el `NotificationListenerService`; puede tardar unos segundos después de activar el permiso.

En la captura, el primer punto no se detecta en la versión 0.4.0 y el segundo todavía figura como pendiente. Por eso el servicio no está activo. La versión 0.5.0 incorpora un mecanismo alternativo de detección, pero no se debe declarar corregido hasta probarla físicamente en ese Redmi.

El manifiesto declara visibilidad para `SMS_DELIVER` y `smsto:`. La app no solicita `READ_SMS` ni `RECEIVE_SMS`, no lee la bandeja SMS y filtra las notificaciones por el paquete SMS predeterminado.

## 3. Condiciones obligatorias antes de desplegar

### A. Preparar una versión Android segura

- [ ] Separar explícitamente los perfiles `staging` y `production` en Gradle.
- [ ] Confirmar que la compilación staging nunca pueda apuntar a producción y que la compilación production nunca use accidentalmente el proyecto de pruebas.
- [ ] Obtener la publishable key de producción desde Supabase en el momento de configurar el perfil; no copiar la clave de staging.
- [ ] Mantener `service_role`, secretos del proveedor y cualquier token de sincronización exclusivamente en Edge Functions/servidor.
- [ ] Configurar una clave de firma Android release persistente mediante secretos de GitHub Actions. No guardar el keystore ni su contraseña en el repositorio, documentación pública ni APK.
- [ ] Compilar AAB/APK release reproducible, verificar el certificado y probar una actualización sobre una instalación previa sin perder datos ni permisos.
- [ ] Mantener nombres/identificadores de app claramente distintos durante staging para evitar que el administrador empareje el móvil equivocado.

### B. Validación física del lector

- [ ] Instalar 0.5.0 staging en el Redmi Note 13.
- [ ] Confirmar que Mensajes continúa como app SMS predeterminada y que el lector aparece como acceso a notificaciones activado.
- [ ] Verificar servicio conectado después de cerrar/abrir la app, reiniciar el teléfono y recuperar el servicio tras una desconexión.
- [ ] Revisar en Xiaomi autoinicio, ahorro de batería y restricciones en segundo plano.
- [ ] Validar notificaciones con pantalla bloqueada, notificaciones agrupadas/expandibles y previsualización de contenido desactivada.
- [ ] Probar avisos ETECSA y PAGOxMOVIL que lleguen de operaciones habituales; no realizar transferencias artificiales ni generar pedidos pagados solo para probar.
- [ ] Verificar que un SMS saliente, un aviso incompleto, otra app y una notificación no compatible no creen eventos de pago.
- [ ] Probar duplicado, notificación editada/republicada, llegada retrasada, cambio de app SMS predeterminada, ausencia temporal de Internet y reanudación de conexión.
- [ ] Confirmar que los eventos permanecen cifrados en el teléfono durante errores temporales y que no se borran al recibir un 4xx o un conflicto.
- [ ] Revocar el acceso a notificaciones y comprobar que la app bloquea la lectura y muestra el estado real.

### C. Validar el recorrido del pedido completo

- [ ] Registro/inicio de sesión, expiración y renovación de sesión PWA.
- [ ] Catálogo: solo productos publicados, disponibles y con región/tipo de ID correctos.
- [ ] Validación de ID de jugador del lado servidor; no confiar solo en validación del navegador.
- [ ] Pedido directo: no crear la orden definitiva hasta que campos, método/submétodo y comprobante se hayan recibido y validado en servidor.
- [ ] Pago iniciado antes de enviar el pedido: cubrir los SMS que llegan 1–3 minutos antes que el pedido.
- [ ] Conciliación: importe, destinatario, referencia, ventana temporal, estado abierto/no consumido, captura almacenada y jugador validado.
- [ ] Ambigüedad: si hay dos pedidos compatibles, no elegir arbitrariamente; retener para revisión.
- [ ] Duplicados/reintentos: un evento solo puede consumir un pedido y un pedido solo puede consumirse una vez.
- [ ] Concurrencia: dos avisos simultáneos no pueden reservar o despachar dos veces la misma orden.
- [ ] Reintento después de timeout: consultar estado antes de volver a enviar al proveedor.
- [ ] Reversos: un pedido fallido no debe dejar al cliente sin reembolso ni producir un doble crédito.

### D. Reglas por canal de pago

| Canal | Comportamiento que debe conservarse |
|---|---|
| Saldo móvil ETECSA | Aviso entrante normalizado; solo pedido único, abierto, no consumido y elegible. Cubrir retrasos, duplicados y avisos previos a crear el pedido. |
| Transfermóvil / PAGOxMOVIL | Único submétodo CUP automatizable actualmente; exigir cuenta receptora configurada, importe, referencia única, pedido único, captura almacenada e ID validado. Si aparece teléfono remitente, compararlo. |
| EnZona | Evento firmado y retenido; no confirmar ni despachar por el aviso SMS sin prueba independiente del abono a la cuenta de la tienda. |
| Bolsa MiTransfer | Revisión manual hasta validar el aviso y el destino real del dinero. |
| iPhone / Banca Remota | Revisión manual mientras no exista un flujo receptor verificable. |
| Coronas | Una compra pagada con cartera conserva su reembolso automático idempotente; recargas de cartera siguen siendo un proceso separado de autorización. |

### E. Proveedor y despacho Central One

- [ ] Construir prueba integral con proveedor simulado que intercepte la red y no permita solicitudes a `portal.centraloneglobal.com`.
- [ ] Simular respuesta satisfactoria, rechazo de jugador, producto no disponible, saldo insuficiente, 4xx, 5xx, timeout antes/después de que el proveedor acepte la orden, respuesta inválida y consulta de estado.
- [ ] Demostrar que el identificador/claim de orden es idempotente y que un timeout ambiguo no repite la recarga.
- [ ] Verificar que solo se envía el snapshot de producto/precio y datos de objetivo validados para esa orden.
- [ ] Verificar reconciliación de estado, reintentos limitados, cola de órdenes atascadas y alertas de discrepancia.
- [ ] Desplegar las funciones candidatas en staging solo cuando exista configuración segura aislada y el test de red simulado esté activo.
- [ ] No utilizar la clave de producción del proveedor como sustituto de un sandbox para pruebas automáticas. Una solicitud real puede consumir saldo y entregar una recarga.

### F. Administración, devoluciones y atención al cliente

- [ ] Probar el panel en escritorio y móvil con pedidos ficticios de cada submétodo.
- [ ] El administrador debe ver usuario, paquete, juego, ID de jugador, importe, método/submétodo, evidencia y estado de conciliación sin exponer secretos del proveedor al cliente.
- [ ] Verificar aprobar/rechazar, doble clic, dos administradores actuando al mismo tiempo y refresco del panel.
- [ ] Pago directo externo: resolver devolución por el método original; no convertirlo a Coronas sin consentimiento explícito del cliente.
- [ ] Compra con Coronas: devolución idempotente y exacta a la cartera.
- [ ] Probar aviso al cliente, historial, seguimiento, ticket de soporte y mensaje de incidencia.
- [ ] Mantener explicación clara de que EnZona/MiTransfer/Banca Remota pueden requerir comprobación manual.

### G. Operación, observabilidad y recuperación

- [ ] Backup reciente de base, Storage y configuración/secretos; comprobar que se puede restaurar en un proyecto separado.
- [ ] Exportar la lista ordenada de migraciones candidatas y compararla con el historial real de producción antes de aplicar nada.
- [ ] Definir orden de migraciones y comprobación posterior de funciones, permisos, triggers, constraints e índices.
- [ ] Documentar rollback de web (volver al commit anterior) y recuperación de base (restaurar backup o migración correctiva hacia delante; no asumir que toda migración es reversible).
- [ ] Alertas para eventos sin conciliar, conflictos/duplicados, teléfono desconectado, cola pendiente, errores del proveedor, pedidos en estado intermedio y saldo de proveedor insuficiente.
- [ ] Comprobar que el service worker/PWA entrega la versión nueva y que el usuario no queda atrapado en un caché anterior.
- [ ] Preparar un interruptor de emergencia que detenga nuevos despachos automáticos sin borrar pedidos ni evidencias y permita continuar revisión manual.

## 4. Orden de salida recomendado

1. Cerrar cambios de código en ramas; revisar PR #151 y ejecutar todos los workflows del HEAD definitivo.
2. Completar perfiles Android staging/production, firma persistente y artefactos release.
3. Terminar la prueba física del lector en el Redmi usando únicamente staging.
4. Crear/ejecutar la suite integral de Central One simulado; comprobar que ninguna llamada de prueba alcance al proveedor real.
5. Desplegar funciones candidatas en staging con secretos de staging y hacer un pedido sintético completo desde checkout hasta estado terminal, incluyendo timeout, reintento, rechazo y reembolso.
6. Ejecutar restauración en proyecto aislado y verificar rollback/recuperación.
7. Hacer revisión final de PR, migraciones, checklist y diferencias staging/producción.
8. Solo con autorización expresa, preparar ventana de producción: backup inmediato, migraciones en orden, funciones, monitorización, verificación de salud y un primer piloto controlado con despacho limitado. Mantener los otros submétodos manuales.
9. Tras el primer piloto, conciliar pedido, proveedor, pago y cartera antes de ampliar el tráfico.

## 5. Criterio para declarar «listo para producción»

No basta con que CI esté verde. Se requiere simultáneamente:

- pruebas automatizadas de tienda, SQL, parser Android y Edge Functions verdes en el mismo HEAD;
- prueba física satisfactoria del lector, con el permiso real concedido;
- recorrido integral del pedido en staging, incluyendo simulación segura del proveedor;
- perfiles de configuración y firma release correctos;
- backup restaurado y procedimiento de recuperación demostrado;
- diferencias de migraciones y funciones auditadas;
- alertas y mecanismo de detener despachos verificados;
- aprobación explícita del propietario para el despliegue.

**Resultado al corte:** CI y compilación Android pasan; la detección alternativa de Mensajes está cubierta por pruebas unitarias; la verificación física, el proveedor simulado integral, los perfiles/firma release y la restauración siguen pendientes. No declarar «100 % libre de fallos»: la meta es que los fallos conocidos tengan pruebas, límites, alertas y recuperación antes de abrir el flujo real.


## Actualización de validación — 27-12-2026 (PR #157 y #159)

### Lector Android staging
- PR #157 separa los flavors Android: staging usa package cu.tiendaelcastillo.etecsa.staging y production conserva el package canónico. CI #434 validó el paquete con aapt, versionName 0.5.0-staging y las guardas de compilación de producción.
- APK staging debug del artifact 17985523427; SHA-256 4c72c36316cbbb4088d58ea5eaf4440492753da6c8ad3616d383f9a498de67a0. El paquete de pruebas no sustituye ni desinstala la app canónica.
- Se creó un panel local mínimo de pairing para staging. Usa autenticación admin contra staging, persistSession=false y únicamente create_pairing_code. El código no se guarda y se limpia de pantalla a los cinco minutos. Su prueba en Chrome Android sigue pendiente.
- La app Mensajes permanece como SMS predeterminada. Al lector solo se le concede acceso a notificaciones; son controles separados.

### Barrera de Central One staging
- PR #159 añade resolver de endpoint por proyecto y protege order, sync, player-validate y read.
- Staging no tiene endpoint del proveedor por defecto y rechaza el dominio real centraloneglobal.com aunque se copie por error en CENTRAL_ONE_BASE_URL. Solo acepta un endpoint HTTPS distinto y explícito para mock/sandbox.
- El proyecto de producción conserva el endpoint oficial por defecto.
- CI #3 validó cuatro funciones Deno y 6/6 tests del resolver; CI de tienda #797 y lector #435 SUCCESS.
- Esta PR aún no está fusionada ni desplegada. No se ha probado aún el mock integral ni se ha llamado al proveedor real.

### Estado actualizado
- PR #157: Android flavors y firma protegida (Draft).
- PR #158: esta checklist (Draft).
- PR #159: aislamiento del proveedor (Draft).
- Producción sin cambios. La prueba física del Redmi, pairing staging, simulador E2E, restore y piloto controlado siguen pendientes.
