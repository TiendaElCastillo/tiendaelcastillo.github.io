# Lector de pagos — Cubacel y Transfermóvil en pruebas

**Versión del prototipo:** 0.5.0  
**Estado:** lector Android conectado al backend de pruebas. No confirma pagos por sí mismo y no contiene credenciales del proveedor ni service_role.

La automatización de pagos solo puede activarse después de que el servidor valide la firma del dispositivo y encuentre una coincidencia única con un pedido elegible. La versión de pruebas apunta al proyecto Supabase de pruebas y no a producción.

## Qué comprueba

- Identifica la aplicación SMS predeterminada primero mediante `Telephony.Sms.getDefaultSmsPackage()` y, si Android/OEM no devuelve el paquete, prueba el manejador predeterminado `smsto:` con `MATCH_DEFAULT_ONLY`. No acepta el selector del sistema ni una aplicación arbitraria. El manifiesto declara la visibilidad `SMS_DELIVER` y `smsto:`.
- Solo inspecciona notificaciones publicadas por esa aplicación SMS.
- Extrae título y texto desde los formatos comunes de notificación: texto ampliado, texto normal, líneas y mensajes de `MessagingStyle`.
- Acepta únicamente el título `ETECSA` y el patrón conocido `Usted ha recibido ... CUP del numero ...`.
- La conciliación ETECSA solo cuenta pedidos abiertos no consumidos (`pending` o `payment_review`) con `central_one_status='not_submitted'`. Un pedido completado antes de la hora de este SMS no bloquea otra compra posterior del mismo importe/teléfono; si una orden fue confirmada después de llegar ese SMS, el evento queda en conflicto y no puede reutilizarse.
- Acepta por separado notificaciones entrantes con título `PAGOxMOVIL` en los dos formatos de Transfermóvil observados: con el móvil del ordenante o sin él.
- En eventos Transfermóvil guarda solo importe, referencia, fecha, paquete, móvil cuando aparezca, hash SHA-256 de la cuenta receptora y sus últimos cuatro dígitos. Nunca conserva el número completo de cuenta ni el texto íntegro del SMS.
- La ruta PAGOxMOVIL solo puede conciliar pedidos CUP cuyo submétodo sea `transfermovil`. Un valor histórico `payment_submethod = NULL` conserva el significado legacy de Transfermóvil; pedidos EnZona, Bolsa MiTransfer y Banca Remota (iPhone) quedan fuera de esta conciliación.
- El propietario decidió confiar operativamente en el aviso entrante PAGOxMOVIL porque coincide con la experiencia real del negocio. El servidor confirma automáticamente cuando el remitente/formato son válidos y coinciden la cuenta BANDEC destinataria, el importe, el Nro. de Transacción único y un solo pedido elegible. Si el móvil aparece, se compara también; su ausencia no bloquea el pago.
- Acepta únicamente el aviso entrante EnZona observado (`ENZONA transferencia recibida · Importe · CUP · No.`). Guarda solo importe y referencia, firma el evento con la clave RSA del teléfono emparejado y lo sincroniza por una ruta independiente. Como el SMS no identifica la cuenta beneficiaria, el backend lo conserva pendiente con `awaiting_independent_bank_credit_confirmation`; no confirma pedidos ni autoriza recargas.
- También detecta de forma diagnóstica el SMS de consulta `Últimas Operaciones` de PAGOxMOVIL (por título y campos de historial como `Número de Transacción`). No lo interpreta ni acredita todavía; el parser de movimientos bancarios requiere una muestra real de la cuenta de la tienda.
- Rechaza transferencias salientes, avisos incompletos y números que no coinciden con el formato móvil cubano que valida el checkout.
- `Bolsa MiTransfer` y `Banca Remota (iPhone)` son submétodos CUP separados y se mantienen en revisión manual; no se confirman mediante el lector ETECSA, PAGOxMOVIL ni EnZona. La automatización de MiTransfer queda pendiente de recibir y validar su SMS real.
- Muestra por separado el permiso de notificaciones, la conexión viva del servicio, la aplicación SMS detectada, Android y la versión instalada.
- Guarda el importe, el teléfono remitente, la hora y una huella del evento. El contenido de cada evento se cifra con AES-GCM usando una clave no exportable de Android Keystore y se almacena en SQLite. No conserva el texto completo del SMS. La app crea además una identidad RSA 2048 en Android Keystore y muestra una huella pública corta para verificar que pudo generarla.
- Deduplica los reavisos locales mediante una clave de evento.
- Permite emparejar el dispositivo con un código de un solo uso emitido por un administrador. El servidor guarda la clave pública y puede revocar el lector.
- Sincroniza la cola cifrada por HTTPS cuando llega un aviso y cuando Android recupera conexión, con WorkManager y reintentos. La clave privada RSA no sale de Android Keystore.
- Conserva localmente los eventos aceptados y rechazados; no elimina automáticamente los eventos que requieren revisión.

## Privacidad y límites de esta versión

No solicita `RECEIVE_SMS` ni lee la bandeja de SMS. Usa HTTPS solo para enviar eventos normalizados firmados al backend de pruebas. Nunca lleva `service_role` ni credenciales Central One. La app no envía recargas directamente: el servidor solo despacha después de validar el evento y el pedido. El permiso de acceso a notificaciones es amplio por diseño de Android; el código filtra localmente la aplicación SMS predeterminada y no guarda notificaciones de otras aplicaciones.

La notificación de Android no constituye una firma criptográfica de ETECSA. El parser se ha contrastado con los formatos facilitados; la validación física de notificaciones en el Redmi aún está pendiente. Los casos ambiguos deben quedarse para revisión.

## Compilar

Requiere JDK 17 y Android SDK. Desde esta carpeta:

```bash
gradle assembleDebug
```

El APK se genera en `app/build/outputs/apk/debug/app-debug.apk`.

## Instalación para esta prueba

1. Si está instalada una compilación de diagnóstico anterior procedente de GitHub Actions, desinstálala antes de instalar la nueva. Las claves de firma de los APK de diagnóstico generados en runners distintos no son las mismas; al desinstalar se borran los ejemplos locales y los permisos.
2. Instala el APK 0.5.0 de diagnóstico generado desde la rama de pruebas.
3. Abre la app y toca **Abrir acceso a notificaciones**. Activa **Lector de pagos · Pruebas**.
4. Vuelve y verifica: acceso **ACTIVADO**, servicio **CONECTADO** y nombre de la aplicación SMS predeterminada (no debe decir «No detectada»).
5. Espera el próximo mensaje ETECSA que llegue normalmente y comprueba si aparecen importe y número.

No hagas una transferencia solo para probar. Usa el próximo aviso real que llegue por una operación normal.



### Diferencia entre aplicación SMS y acceso a notificaciones

Son dos ajustes independientes y ambos deben estar correctos:

- **Aplicación SMS predeterminada:** debe seguir siendo **Mensajes** (Google Messages o la app Mensajes que utiliza el teléfono). No selecciones «Lector de pagos» como aplicación SMS predeterminada; el lector no es una app para enviar ni recibir SMS.
- **Acceso a notificaciones:** activa **Lector de pagos · Pruebas** en los ajustes de acceso a notificaciones de Android. Es el permiso que permite al servicio recibir los avisos que publica Mensajes.
- **Servicio lector:** después de conceder el acceso, vuelve a la app y espera a que Android conecte el servicio. Si queda en «Esperando conexión», revisa batería/autoinicio en Xiaomi, pero no confundas ese estado con la detección de la app SMS.

La versión 0.5.0 añade una vía de detección alternativa del manejador SMS predeterminado para los dispositivos donde la API principal devuelve null. La captura de la versión 0.4.0 no verifica esta corrección; la comprobación definitiva requiere instalar 0.5.0 en el Redmi y validar el estado allí.

**No emparejes todavía con producción.** El APK 0.5.0 de diagnóstico apunta a Supabase staging. Su prueba física debe hacerse únicamente con el panel de pruebas y con avisos que lleguen por operaciones normales; no hagas transferencias de prueba ni pedidos reales para validar el lector.

## Transferencia CUP y PAGOxMOVIL

La app solo recibe avisos que publica la aplicación SMS predeterminada. PAGOxMOVIL se trata como un flujo separado de ETECSA. El cliente deberá:

1. Introducir el teléfono de la tienda en el campo «Móvil a confirmar» de Transfermóvil.
2. Activar «El destinatario recibe mi número…» es recomendable porque añade una comprobación adicional cuando el aviso incluye el móvil del ordenante, pero es opcional.
3. Introducir el Nro. de Transacción y adjuntar en el checkout la captura del pago. El móvil del cliente también es opcional para Transferencia CUP; si el SMS lo incluye y el pedido también lo aporta, deben coincidir.

Si el aviso no contiene el móvil del remitente, el servidor puede conciliarlo con tarjeta destinataria, importe y Nro. de Transacción exactos, siempre que exista un único pedido elegible. Si el móvil aparece, también debe coincidir con el pedido. Una tarjeta distinta, un importe/referencia incorrectos o varios pedidos compatibles bloquean la acreditación automática.

## Conectar el lector al proyecto de pruebas

1. Abre el archivo `admin/ete-cubacel-pruebas.html` desde un servidor local o una vista previa privada del branch de desarrollo. No lo abras desde la web pública de producción.
2. Inicia sesión con la cuenta administradora del proyecto de pruebas.
3. Genera un código de un solo uso y úsalo en la app.
4. Comprueba en el panel que el dispositivo aparece activo.
5. No uses credenciales de producción y no realices transferencias solo para probar. La validación de campo se hará cuando llegue una notificación real de una operación normal.

## Firma de la versión final

Los APK de diagnóstico de CI son de desarrollo y no tienen una firma estable para actualizaciones. Antes de distribuir la versión final hay que configurar una clave privada de firma persistente mediante secretos de GitHub Actions. Esa clave no se almacenará en este repositorio ni dentro del APK. Así las futuras versiones podrán actualizarse sin desinstalar y sin perder permisos.



## Otros avisos de transferencias CUP investigados

- **Transfermóvil:** sus mensajes oficiales utilizan el remitente `PAGOxMOVIL`. El mensaje enviado al móvil que el pagador introduce como aviso de destinatario no es prueba de que el dinero ya se haya acreditado en la cuenta del negocio; BANDEC indica que hay que comprobar el saldo/últimas operaciones.
- **EnZona:** utiliza el remitente `EnZona`. Existe un parser estricto basado en el ejemplo proporcionado por el propietario y un evento firmado que se sincroniza al backend. El aviso conocido contiene importe y referencia, pero no identifica la cuenta beneficiaria; por eso no confirma pagos ni despacha pedidos hasta que exista una señal independiente del abono bancario.
- **Kiosco Bandec:** es un servicio opcional de notificaciones bancarias de BANDEC. No es necesario para el flujo acordado y no se exigirá configurarlo. No se ha confirmado públicamente el identificador exacto de su SMS.
- **Banca Remota y otras apps alternativas:** las fuentes consultadas no acreditan un remitente SMS universal para ellas; algunas alternativas no ofrecen aviso SMS al receptor. Una captura enviada por el cliente no sustituye la verificación del abono.

Por decisión del propietario (PR #148), el SMS PAGOxMOVIL puede confirmar operativamente un pedido si supera todas las comprobaciones exactas descritas arriba: tarjeta BANDEC destinataria, importe, referencia, único pedido elegible, captura almacenada, ID validado y móvil cuando aparece en ambos lados. Como control adicional, el propietario revisará periódicamente «Últimas Operaciones» de la cuenta BANDEC receptora. Esa revisión detecta diferencias, pero no es requisito previo para cada compra. Kiosco Bandec no forma parte del flujo obligatorio.

## EnZona, Banca Remota (iPhone) y Bolsa MiTransfer (alcance actual)

El lector reconoce EnZona aparte de PAGOxMOVIL. Se añadió un reconocedor estricto basado en el ejemplo textual proporcionado por el propietario:

~~~text
ENZONA transferencia recibida Importe: 700.00 CUP No.: D7M70sRlkv1z
~~~

El lector extrae importe y número de operación, guarda el evento normalizado en la cola cifrada, lo firma con la clave RSA no exportable del Android Keystore y lo sincroniza por la ruta independiente `sync_enzona_event`. No conserva el cuerpo íntegro del SMS.

**Límite de seguridad vigente:** el aviso observado no incluye la tarjeta/cuenta beneficiaria. Una investigación de elTOQUE describe que el teléfono que recibe la confirmación EnZona puede ser el de un trabajador y no necesariamente el titular de la cuenta. Por eso importe + referencia no prueban que el dinero llegó a la cuenta de Tienda El Castillo. El backend conserva el evento pendiente con motivo `awaiting_independent_bank_credit_confirmation`; no confirma el pedido ni permite el despacho automático a Central One. Hace falta una evidencia independiente del crédito bancario antes de habilitar esa ruta.

**Banca Remota (iPhone)** es el cuarto submétodo CUP destinado a clientes que pagan mediante la aplicación Banca Remota/USSD desde iPhone. La etiqueta visible en la tienda es «iPhone». No es Apple Pay ni una pasarela de Apple y permanece desactivado/manual hasta validar aplicación, destino y pantalla de confirmación. No debe confundirse con EnZona: cuando el cliente usa EnZona (también desde Safari, si corresponde), debe seleccionar EnZona y su pago conserva el mismo estado pendiente hasta una confirmación independiente del abono.

**Bolsa MiTransfer** es un monedero móvil con saldos CUP/USD separado del saldo principal de la línea. Puede mover fondos hacia tarjetas bancarias, pero aún no tenemos una muestra verificada de la notificación que recibe el negocio cuando un cliente paga desde su Bolsa MiTransfer. El lector no inventa un remitente ni trata ese pago como saldo móvil. Hasta obtener esa muestra, la conciliación automática específica de MiTransfer queda pendiente y el pago requiere el flujo manual de revisión existente.

La auditoría manual de «Últimas Operaciones» para PAGOxMOVIL sigue siendo periódica, no un requisito previo de cada compra.

## Reintentos seguros del lector

La cola conserva los avisos si el backend responde con errores temporales. Los HTTP 408 (timeout), 425 (reintento temprano), 429 (límite de solicitudes) y 5xx se marcan para reintento mediante WorkManager; no se descartan como avisos inválidos. Los errores 4xx permanentes de autenticación, validación o conflicto sí pasan a revisión y no se reintentan indefinidamente.
