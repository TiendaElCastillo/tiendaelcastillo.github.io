# Diseño de backend — pagos Cubacel ETECSA

**Estado: especificación de implementación pendiente de verificar en Supabase de pruebas.** Este documento no habilita cambios en producción ni autoriza pagos/recargas de prueba.

## Flujo comercial que no debe cambiar

El orden del cliente se mantiene idéntico al actual:

1. El cliente transfiere primero el saldo móvil a la línea receptora de la tienda.
2. Puede esperar entre 2 y 3 minutos antes de enviar el pedido en la web.
3. Completa el pedido actual con el juego, paquete, datos del jugador, teléfono desde el que transfirió y captura del comprobante.
4. La web registra el pedido y lo deja en revisión de pago, como hoy.

No cambiar este flujo por un “pedido previo al pago”. El SMS puede llegar entre 1 y 3 minutos después de la transferencia; por eso puede llegar antes o después de que el pedido exista.

## Conciliación bilateral

El backend debe conservar cada SMS entrante ETECSA reconocido aunque todavía no exista pedido compatible.

Hay dos puntos de entrada a una única función atómica de conciliación:

- Al guardar un evento SMS: buscar pedidos móviles recientes en estado `payment_review`.
- Al entrar un pedido en `payment_review`: buscar eventos SMS ETECSA recientes que sigan sin utilizar.

La comparación utiliza:

- remitente exactamente `ETECSA`;
- patrón de entrada `Usted ha recibido ... CUP del numero ...`;
- número remitente de ocho dígitos, normalizado con el prefijo +53 del pedido;
- importe exacto en CUP, normalizado a dos decimales;
- fecha de publicación de la notificación frente a `orders.created_at`, con una ventana inicial de ±6 minutos que se ajustará con evidencia real.

La frase `Usted ha transferido` nunca puede confirmar un pago. No se debe usar el saldo principal que aparece en el cuerpo como importe de la operación.

Solo se concilia un pedido directo de `Saldo móvil` que ya tenga captura subida y asociada, datos del jugador validados, método, teléfono e importe coincidentes, y que no esté pagado ni enviado al proveedor.

Si hay una sola coincidencia, el servidor puede registrar el pago confirmado. Si hay cero coincidencias, el SMS queda pendiente y se vuelve a evaluar cuando se cree el pedido. Si hay varias coincidencias, se deja en revisión; nunca se escoge la más cercana por intuición.

## Emparejamiento y firma del dispositivo

El primer enlace requiere un código de emparejamiento generado por un administrador autorizado, de un solo uso y con caducidad breve (objetivo inicial: 5 minutos). El backend guarda únicamente el hash del código y lo consume dentro de una transacción; el código no es una contraseña permanente.

El cliente crea una identidad UUID por instalación y un par RSA de 2048 bits dentro de Android Keystore. La clave privada no es exportable. El servidor almacena la clave pública SPKI/DER codificada en Base64 y el fingerprint SHA-256, y puede revocar el dispositivo sin reinstalar la app.

Cada petición de evento incluye `deviceId`, `nonce` UUID, `createdAt` (milisegundos Unix), el evento normalizado y firma `SHA256withRSA` en Base64. La firma se calcula sobre UTF-8 con este contrato exacto, separado por saltos de línea LF:

```text
ETE_CUBACEL_EVENT_V1
deviceId
nonce
createdAt
eventId
sender
amount
currency
senderPhone
packageName
messageTime
postedAt
```

Los valores firmados se normalizan y validan en cliente y servidor. El identificador `eventId` es SHA-256 de `packageName|amount|senderPhone|messageTime`; el servidor lo recalcula y lo compara antes de aceptar. Así no se limita a confiar en una huella arbitraria enviada por el APK. La función Edge verifica RSA PKCS#1 v1.5/SHA-256 mediante WebCrypto usando la clave pública registrada. La petición usa una hora/nonce nuevos cuando se sincroniza; `postedAt` conserva la hora original del aviso aunque el teléfono haya estado sin Internet. El servidor registra cada nonce con restricción única, valida que `createdAt` esté dentro de una tolerancia inicial de ±5 minutos respecto a su reloj (la app crea una firma nueva al sincronizar), verifica la activación/revocación del dispositivo y no vuelve a aceptar una misma huella. La fecha `postedAt` del SMS se conserva aunque el teléfono lleve horas sin Internet.

La firma demuestra que el evento fue emitido por la app emparejada, no que el aviso sea criptográficamente firmado por ETECSA. La detección del origen de notificación y la coincidencia de los datos del pedido siguen siendo obligatorias.

## Persistencia e idempotencia a diseñar

El esquema de pruebas deberá contar con:

- Registro privado de dispositivos lectores autorizados, con clave pública RSA, fingerprint, estado de revocación y metadatos mínimos. El código de emparejamiento de un solo uso se guarda solo como hash.
- Bandeja privada de eventos SMS, con huella/fingerprint único, remitente, importe, número de origen, fecha de publicación, fecha de recepción por servidor, nonce consumido y estado de conciliación.
- Vínculo único entre un evento y un pedido. Un evento no puede confirmar más de un pedido, y un pedido no puede consumir dos eventos.
- Operación atómica que bloquee el evento y el pedido, compruebe todos los campos y escriba la confirmación sin carreras.
- Auditoría que distinga confirmación manual y confirmación automática ETECSA, sin suplantar un ID de administrador.
- Cola de despacho móvil con idempotencia y reintentos del servidor.

No guardar el texto completo del SMS cuando basten los datos ya extraídos. No enviar otras notificaciones del teléfono al backend.

## Despacho automático de la recarga

Tras una conciliación única:

1. El backend registra el pago externo como confirmado por ETECSA.
2. Una ruta interna, solo de servidor, habilita el pedido para envío.
3. Se reutilizan validaciones actuales de jugador, región, paquete activo, stock, precio y saldo disponible del proveedor.
4. Se reclama el pedido con una clave de idempotencia estable y se envía una sola orden.
5. Si la respuesta del proveedor es ambigua, no se repite a ciegas; se consulta la orden con la misma clave.
6. La sincronización existente continúa actualizando el estado.
7. El pedido solo pasa a entregado cuando el proveedor confirma `completed`.

La aplicación Android nunca tendrá `service_role`, claves del proveedor ni permiso para aprobar pagos directamente. Debe enviar eventos autenticados al backend mediante firma RSA de su clave Android Keystore, usando una identidad emparejada y revocable.

En Android, los eventos quedan en SQLite local. El payload de cada fila se cifra con AES-GCM usando una clave AES no exportable de Android Keystore. El event_id y los estados operativos mínimos se guardan como metadatos para deduplicar y reintentar. Los eventos nuevos se conservan localmente hasta que el servidor confirme su recepción.

## Criterios de aceptación antes de producción

- SMS antes del pedido y pedido antes del SMS, ambos dentro de la ventana.
- Retraso de SMS de 1, 2, 3 y 5 minutos, y orden creada 2–3 minutos después de transferir.
- Avisos repetidos, app reiniciada y evento reenviado tras pérdida de Internet.
- SMS saliente, remitente distinto, texto incompleto, importe distinto, teléfono distinto.
- Dos pedidos compatibles, dos eventos compatibles y un evento ya consumido.
- Pedido sin captura, sin validación del jugador o que ya se haya enviado.
- Proveedor lento, sin saldo, fallo y respuesta incierta.
- Verificar que nunca se genera una segunda recarga por reintentos.
- Mantener intactos Transferencia CUP, USDT y Coronas.

Hasta que se pueda leer y probar el esquema en Supabase de pruebas, no ejecutar migraciones, funciones ni despachos. No se tocará Supabase de producción en esta fase.


## Contrato de huella del SMS (validación del servidor)

La app calcula el ID de evento en hexadecimal minúscula como:

```text
SHA-256( packageName + "|" + amount + "|" + senderPhone + "|" + messageTime )
```

- `packageName`: paquete de la aplicación SMS que Android identifica como predeterminada.
- `amount`: importe ETECSA normalizado con dos decimales.
- `senderPhone`: ocho dígitos normalizados, prefijo cubano 5 o 6.
- `messageTime`: milisegundos Unix de la notificación/mensaje según MessagingStyle; fallback a `Notification.when` y después a `StatusBarNotification.postTime`.

El servidor recalcula SHA-256 y exige igualdad exacta con `eventId`. La firma RSA también incluye esos cuatro datos, el `postedAt` original (hora en que Android publicó el aviso), el importe, el teléfono, remitente y divisa. Esta huella evita que el cliente cambie el contenido manteniendo el mismo ID. El teléfono sigue siendo el punto de observación: la firma no convierte el SMS en una notificación firmada por ETECSA.
