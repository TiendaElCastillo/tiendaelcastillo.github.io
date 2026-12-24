# Lector ETECSA — diagnóstico Android

**Versión del prototipo:** 0.2.0  
**Estado:** lector local de diagnóstico. Todavía no confirma pagos, no envía eventos a Supabase ni inicia recargas.

## Qué comprueba

- Identifica la aplicación SMS predeterminada mediante `Telephony.Sms.getDefaultSmsPackage()`. El manifiesto declara la visibilidad `SMS_DELIVER` necesaria desde Android 11.
- Solo inspecciona notificaciones publicadas por esa aplicación SMS.
- Extrae título y texto desde los formatos comunes de notificación: texto ampliado, texto normal, líneas y mensajes de `MessagingStyle`.
- Acepta únicamente el título `ETECSA` y el patrón conocido `Usted ha recibido ... CUP del numero ...`.
- Rechaza transferencias salientes, avisos incompletos y números que no coinciden con el formato móvil cubano que valida el checkout.
- Muestra por separado el permiso de notificaciones, la conexión viva del servicio, la aplicación SMS detectada, Android y la versión instalada.
- Guarda el importe, el teléfono remitente, la hora y una huella del evento. El contenido de cada evento se cifra con AES-GCM usando una clave no exportable de Android Keystore y se almacena en SQLite. No conserva el texto completo del SMS.
- Deduplica los reavisos locales mediante una clave de evento.

## Privacidad y límites de esta versión

No solicita `RECEIVE_SMS`, no lee la bandeja de SMS, no tiene permiso de Internet, no transmite información y no autoriza pagos ni recargas. El permiso de acceso a notificaciones es amplio por diseño de Android; el código filtra localmente la aplicación SMS predeterminada y no guarda notificaciones de otras aplicaciones.

La notificación de Android no constituye una firma criptográfica de ETECSA. Antes de activar la automatización se debe comprobar el formato real del SMS en el Redmi y exigir coincidencia exacta con el pedido en el servidor. Los casos ambiguos deben quedarse para revisión.

## Compilar

Requiere JDK 17 y Android SDK. Desde esta carpeta:

```bash
gradle assembleDebug
```

El APK se genera en `app/build/outputs/apk/debug/app-debug.apk`.

## Instalación para esta prueba

1. Si está instalada una compilación de diagnóstico anterior procedente de GitHub Actions, desinstálala antes de instalar la nueva. Las claves de firma de los APK de diagnóstico generados en runners distintos no son las mismas; al desinstalar se borran los ejemplos locales y los permisos.
2. Instala el APK 0.2.0.
3. Abre la app y toca **Abrir acceso a notificaciones**. Activa **Lector ETECSA (prueba)**.
4. Vuelve y verifica: acceso **ACTIVADO**, servicio **CONECTADO** y nombre de la aplicación SMS predeterminada (no debe decir «No detectada»).
5. Espera el próximo mensaje ETECSA que llegue normalmente y comprueba si aparecen importe y número.

No hagas una transferencia solo para probar. Usa el próximo aviso real que llegue por una operación normal.

## Firma de la versión final

Los APK de diagnóstico de CI son de desarrollo y no tienen una firma estable para actualizaciones. Antes de distribuir la versión final hay que configurar una clave privada de firma persistente mediante secretos de GitHub Actions. Esa clave no se almacenará en este repositorio ni dentro del APK. Así las futuras versiones podrán actualizarse sin desinstalar y sin perder permisos.

## Compilar

Requiere JDK 17 y Android SDK. Desde esta carpeta:

```bash
gradle assembleDebug
```

El APK se genera en `app/build/outputs/apk/debug/app-debug.apk`.
