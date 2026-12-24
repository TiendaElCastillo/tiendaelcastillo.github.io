# Lector ETECSA — prototipo de diagnóstico

Esta aplicación todavía **no confirma pagos ni envía recargas**. Su único propósito es comprobar en el Redmi si la aplicación SMS predeterminada publica una notificación que exponga:

- título/remitente exactamente `ETECSA`;
- texto con el patrón `Usted ha recibido ... CUP del numero ...`;
- aplicación de origen igual a la aplicación SMS predeterminada del teléfono.

No solicita el permiso `RECEIVE_SMS`, no lee la bandeja de SMS y no tiene permiso de Internet. Solo guarda localmente los datos estructurados de los mensajes entrantes ETECSA reconocidos. No conserva ni transmite otras notificaciones.

## Compilar

Requiere JDK 17 y Android SDK. Desde esta carpeta:

```bash
gradle assembleDebug
```

El APK de diagnóstico se genera en `app/build/outputs/apk/debug/app-debug.apk`.

## Uso de diagnóstico

1. Instalar el APK en un Android 8.0 o superior.
2. Abrir la aplicación y tocar **Abrir acceso a notificaciones**.
3. Activar el acceso para **Lector ETECSA (prueba)**.
4. Regresar a la aplicación y comprobar que aparezca **ACTIVADO** y el nombre de la aplicación SMS predeterminada.
5. Cuando llegue un SMS real de ETECSA, abrir de nuevo el lector y comprobar si detectó importe y número remitente.

No hacer una transferencia solo para probar el prototipo. Usar el siguiente SMS real que llegue por una operación normal.

## Resultado que necesitamos

- Si aparece el SMS con importe y teléfono: la lectura por notificaciones es viable en este teléfono y podemos avanzar con el enlace seguro al backend.
- Si no aparece: revisar cómo la aplicación SMS muestra las notificaciones, si oculta su contenido o si el título no es exactamente `ETECSA`. No dar por válida la automatización hasta resolverlo.

La app no inicia recargas, no modifica pedidos y no se conecta a Tienda El Castillo.
