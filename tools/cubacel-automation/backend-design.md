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

## Persistencia e idempotencia a diseñar

El esquema de pruebas deberá contar con:

- Registro privado de dispositivos lectores autorizados, con credencial revocable almacenada solo como hash.
- Bandeja privada de eventos SMS, con huella/fingerprint único, remitente, importe, número de origen, fecha de publicación, fecha de recepción por servidor y estado de conciliación.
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

La aplicación Android nunca tendrá `service_role`, claves del proveedor ni permiso para aprobar pagos directamente. Debe enviar eventos autenticados al backend usando una credencial de dispositivo revocable.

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
