# Lector de pagos — Cubacel y Transfermóvil en pruebas

**Versión del prototipo:** 0.4.0  
**Estado:** lector Android conectado al backend de pruebas. No confirma pagos por sí mismo y no contiene credenciales del proveedor ni service_role.

La automatización de pagos solo puede activarse después de que el servidor valide la firma del dispositivo y encuentre una coincidencia única con un pedido elegible. La versión de pruebas apunta al proyecto Supabase de pruebas y no a producción.

## Qué comprueba

- Identifica la aplicación SMS predeterminada mediante `Telephony.Sms.getDefaultSmsPackage()`. El manifiesto declara la visibilidad `SMS_DELIVER` necesaria desde Android 11.
- Solo inspecciona notificaciones publicadas por esa aplicación SMS.
- Extrae título y texto desde los formatos comunes de notificación: texto ampliado, texto normal, líneas y mensajes de `MessagingStyle`.
- Acepta únicamente el título `ETECSA` y el patrón conocido `Usted ha recibido ... CUP del numero ...`.
- Acepta por separado notificaciones entrantes con título `PAGOxMOVIL` en los dos formatos de Transfermóvil observados: con el móvil del ordenante o sin él.
- En eventos Transfermóvil guarda solo importe, referencia, fecha, paquete, móvil cuando aparezca, hash SHA-256 de la cuenta receptora y sus últimos cuatro dígitos. Nunca conserva el número completo de cuenta ni el texto íntegro del SMS.
- Un aviso PAGOxMOVIL sin móvil de ordenante puede conservarse como señal preliminar y asociarse por tarjeta destinataria, importe y Nro. de Transacción. Si el móvil aparece, se añade como comprobación extra. **Incluso con coincidencia exacta, el pago permanece pendiente hasta verificar un crédito independiente en la cuenta bancaria receptora.**
- **Bloqueo de seguridad actual:** PAGOxMOVIL no demuestra por sí solo que BANDEC haya acreditado el dinero en la cuenta receptora. El evento se conserva pendiente y no puede confirmar el pago ni despachar a Central One hasta que llegue una verificación independiente del libro bancario de la cuenta.
- Detecta el remitente `EnZona` y muestra un estado diagnóstico específico, pero no guarda el contenido ni acredita pedidos; el parser permanece pendiente de una muestra real completa.
- También detecta de forma diagnóstica el SMS de consulta `Últimas Operaciones` de PAGOxMOVIL (por título y campos de historial como `Número de Transacción`). No lo interpreta ni acredita todavía; el parser de movimientos bancarios requiere una muestra real de la cuenta de la tienda.
- Rechaza transferencias salientes, avisos incompletos y números que no coinciden con el formato móvil cubano que valida el checkout.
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
2. Instala el APK 0.4.0.
3. Abre la app y toca **Abrir acceso a notificaciones**. Activa **Lector de pagos · Pruebas**.
4. Vuelve y verifica: acceso **ACTIVADO**, servicio **CONECTADO** y nombre de la aplicación SMS predeterminada (no debe decir «No detectada»).
5. Espera el próximo mensaje ETECSA que llegue normalmente y comprueba si aparecen importe y número.

No hagas una transferencia solo para probar. Usa el próximo aviso real que llegue por una operación normal.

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
- **EnZona:** utiliza el remitente `EnZona` para avisos SMS al receptor. La documentación de EnZona describe SMS para transferencias a tarjeta y pagos por QR. El parser todavía no está implementado porque falta una muestra real y completa del SMS para definir campos, referencias y fecha sin adivinar.
- **Kiosco Bandec:** permite configurar avisos bancarios por SMS o correo de transferencias recibidas/enviadas, depósitos y operaciones originadas por EnZona, Transfermóvil y Kiosco Bandec. También admite toDus como canal de notificaciones. Aún no se ha confirmado públicamente el identificador exacto del remitente SMS ni el formato completo; se necesita una muestra real de la cuenta de la tienda.
- **Banca Remota y otras apps alternativas:** las fuentes consultadas no acreditan un remitente SMS universal para ellas; algunas alternativas no ofrecen aviso SMS al receptor. Una captura enviada por el cliente no sustituye la verificación del abono.

Hasta que se integre una notificación bancaria independiente de crédito, el flujo CUP permanece en espera. El lector no debe tratar un SMS del pagador como confirmación de dinero recibido.
