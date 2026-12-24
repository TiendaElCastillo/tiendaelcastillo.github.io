# Diseño de automatización — Transferencia CUP

**Estado: preparación funcional y técnica. No se ha activado ni desplegado ninguna automatización de transferencias.** La ruta manual actual debe seguir trabajando exactamente igual.

## Lo que ya hace el checkout

La función actual \`private.submit_payment_proof(...)\` establece el contrato que debemos respetar:

- El pedido tiene método \`Transferencia CUP\` y origen \`direct\`.
- El cliente envía el número de transacción bancaria (\`payment_reference\`), teléfono móvil de origen (\`payment_sender_phone\`) y captura del comprobante.
- La base normaliza la referencia a mayúsculas y elimina espacios.
- La referencia debe tener entre 3 y 100 caracteres y no puede haberse usado en otro pedido ni en un depósito de billetera.
- Se guarda \`payment_reported_amount = NULL\`; el importe esperado se toma de \`orders.price\`, que el servidor calcula desde el producto.
- La captura debe estar realmente subida al bucket \`payment-proofs\`.
- El pedido pasa a \`payment_review\`, y sus datos no deben poder editarse después.

Por tanto, el comparador automático no debe inventar un importe declarado por el cliente ni modificar el checkout. La futura confirmación deberá cotejar el importe comunicado por la fuente bancaria con el precio CUP canónico, y exigir que ese campo siga nulo.

## Arquitectura propuesta, separada de Cubacel

Mantener el mismo principio de eventos seguros, pero con un adaptador por cada fuente bancaria:

1. El teléfono observa solo notificaciones de las aplicaciones bancarias/Transfermóvil que se hayan identificado y autorizado expresamente.
2. Cada adaptador reconoce únicamente avisos entrantes de dinero recibido. Rechaza transferencias salientes, notificaciones genéricas, textos incompletos y remitentes no identificados.
3. El adaptador extrae, cuando existan: entidad/app de origen, importe CUP, referencia o número de transacción, teléfono de origen, cuenta/tarjeta receptora identificable y hora de publicación.
4. El evento se firma desde el mismo dispositivo emparejado, se cifra en la cola local y se envía al backend. No debe conservarse el texto completo del SMS si basta con los campos normalizados.
5. El servidor valida el origen, firma, dispositivo activo, nonce y huella única.
6. La conciliación compara la referencia normalizada de la notificación con \`orders.payment_reference\`, el número de origen con \`orders.payment_sender_phone\`, el importe recibido con \`orders.price\`, \`payment_reported_amount IS NULL\`, el método \`Transferencia CUP\`, origen \`direct\`, estado \`payment_review\`, captura presente y jugador validado.
7. Una única coincidencia permite registrar la confirmación automática auditada. Cero coincidencias permanece pendiente; más de una coincidencia o cualquier conflicto se envía a revisión.
8. El pedido confirmado entra por una reclamación interna separada, reutiliza el despacho actual de Central One y su idempotencia. El pedido solo se marca entregado con respuesta \`completed\`.

El evento CUP debe tener su propia tabla privada, su clave única por referencia/entidad/fingerprint y su auditoría. No debe reutilizar la tabla de eventos ETECSA ni permitir que un SMS de Cubacel confirme una transferencia bancaria.

## Varias tarjetas o cuentas receptoras

La tienda puede recibir transferencias en más de una tarjeta/cuenta. Antes de automatizar habrá que conocer cómo identifica la notificación cuál recibió el dinero.

- Si el aviso muestra la cuenta receptora, guardar un alias interno de esa cuenta y validarlo contra una lista autorizada del comercio.
- Si no la muestra, no adivinar la tarjeta a partir del importe o del teléfono. Se podrá conciliar solo cuando la referencia y los demás datos sean únicos y el origen esté suficientemente identificado.
- Una transferencia de una cuenta distinta o un formato no reconocido no debe confirmar automáticamente.

## Información que falta para comenzar la implementación real

No está verificado el formato de las notificaciones bancarias que recibe el teléfono ni qué aplicaciones son las fuentes autorizadas. Antes de programar un parser específico se necesita observar, sin hacer una transferencia artificial, un aviso real que llegue normalmente y confirmar:

- nombre exacto del remitente mostrado por Android y paquete de la app que publica la notificación;
- ejemplo completo del texto entrante, ocultando datos personales que no sean necesarios;
- campos que aparecen para importe, referencia, teléfono de origen y tarjeta receptora;
- formato de los avisos de salida para poder rechazarlos;
- qué tarjetas/cuentas actuales corresponden a cada tipo de notificación.

No se necesitan contraseñas, PIN, claves bancarias, números completos de tarjeta ni códigos de autenticación. No enviar credenciales bancarias a la app ni al repositorio.

## Pruebas obligatorias antes de producción

- Referencia duplicada o ya usada en otro pedido/depósito.
- Dos pedidos con la misma referencia, mismo teléfono o datos conflictivos.
- Aviso entrante antes/después de crear el pedido.
- Notificación de salida, aviso repetido, mensaje recortado o remitente falso.
- Importe distinto del precio canónico, cuenta receptora no autorizada y teléfono diferente.
- Pedido sin captura o sin validación de jugador.
- Dispositivo revocado, firma inválida, nonce reutilizado y reintentos sin conexión.
- Confirmación automática seguida de un único despacho Central One, sin duplicar la recarga.
- Confirmación manual simultánea: el sistema debe detectar el conflicto y no consumir dos veces el pago.

## Aislamiento obligatorio

La primera implementación se hará en una rama de desarrollo y un proyecto Supabase de pruebas. La revisión manual seguirá disponible en todo momento. No se modificarán checkout ni producción hasta superar las pruebas y recibir autorización explícita.


## Implementación PAGOxMOVIL — 24/12/2026

El propietario compartió dos formatos reales de notificación (se usan datos sintéticos en los fixtures del repositorio):

- Aviso entrante con móvil del ordenante: «El titular del teléfono ... le ha realizado una transferencia a la cuenta ... de ... CUP. Nro. Transacción ... Fecha: ...».
- Aviso entrante sin móvil del ordenante: «Se ha realizado una transferencia a la cuenta ... de ... CUP. Nro. Transacción ... Fecha: ...».

Decisiones y comportamiento implementado:

- «Móvil a confirmar» es el móvil de la tienda donde se recibe el aviso.
- La casilla «El destinatario recibe mi número…» es separada. El checkout explica ambos pasos y exige una confirmación del cliente antes de enviar el pedido.
- La confirmación del cliente no se considera prueba. El parser debe encontrar realmente el móvil del ordenante en el SMS.
- Se acepta solo el título PAGOxMOVIL y la aplicación SMS predeterminada. Se reconocen los dos formatos entrantes; se rechazan avisos salientes, incluyendo «Usted ha transferido…».
- Si el móvil del ordenante falta, el evento entra en \`manual_review_missing_sender_phone\` y no se vincula automáticamente.
- El móvil presente se normaliza a los ocho dígitos nacionales. La conciliación utiliza referencia, teléfono, importe CUP canónico, cuenta receptora permitida, fecha/tiempo y una única coincidencia.
- La cuenta completa se transforma a SHA-256 dentro de Android. En cola local, API, base de datos y panel solo se conservan hash, últimos cuatro dígitos y etiqueta interna.
- Una cuenta aún no registrada no impide guardar el aviso: queda en \`manual_review_unknown_recipient\`. Al registrarse/reactivarse la cuenta, el trigger reintenta la conciliación.
- Si varios avisos intentan vincular el mismo pedido, el segundo queda en conflicto. Las referencias repetidas se deduplican aunque el paquete de notificación cambie.
- Si hay una coincidencia única y válida, el evento queda en \`awaiting_credit_verification\`. Esto **no** confirma el pago, no actualiza el pedido a \`processing\` y no llama a Central One.

## Qué falta para completar la acreditación automática CUP

El aviso PAGOxMOVIL es la primera señal disponible, pero no hemos establecido todavía que sea evidencia suficiente, autenticable e independiente del crédito final de la cuenta beneficiaria. Para no enviar recargas con dinero no acreditado, la arquitectura deja \`credit_verified_at\` nulo hasta identificar y validar la notificación bancaria independiente (o una fuente autorizada de consulta de abonos).

El propietario debe confirmar qué banco recibe las transferencias y aportar un ejemplo redactado del mensaje/notificación que llega **cuando el banco ya acredita el dinero**. No se necesitan PIN, contraseñas, códigos de autenticación ni números completos de cuenta.

