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

## Confirmación BANDEC — criterio acordado con el propietario

El propietario confirmó el 24/12/2026 que la tarjeta receptora es de **BANDEC** y que el aviso PAGOxMOVIL llega cuando se realiza la transferencia. También identificó el riesgo principal: el cliente puede poner el móvil de la tienda en «Móvil a confirmar», pero enviar el dinero a otra tarjeta. Por tanto, que el SMS llegue al teléfono de la tienda no prueba que el dinero haya llegado a la tarjeta correcta.

La condición para acreditar automáticamente es que se cumplan **todas** estas comprobaciones:

1. El aviso procede de la aplicación SMS predeterminada, con título PAGOxMOVIL, y el dispositivo emparejado firma los campos.
2. El número de cuenta/tarjeta destinataria incluido en el SMS, convertido a SHA-256, coincide con la cuenta o tarjeta que aparece actualmente en las instrucciones activas de «Transferencia CUP» del checkout.
3. Esa misma huella está registrada como cuenta receptora BANDEC autorizada en el panel de pruebas.
4. El importe CUP coincide exactamente con el precio canónico del pedido.
5. El Nro. de Transacción coincide exactamente con la referencia que el cliente introdujo en su pedido.
6. El móvil del ordenante está presente y coincide con el móvil indicado en el pedido.
7. Existe un único pedido compatible, con comprobante realmente almacenado, ID de jugador validado, método «Transferencia CUP», origen directo y estado `payment_review`.

Si la tarjeta destinataria no coincide, el evento queda en `manual_review_recipient_mismatch`. Si el SMS no incluye el móvil del ordenante, queda en `manual_review_missing_sender_phone`. No se infiere la tarjeta correcta por el móvil de confirmación, el importe ni la referencia.

La tarjeta completa se transforma a SHA-256 y se compara en el servidor. La lista privada solo conserva la huella, últimos cuatro dígitos, etiqueta interna y banco; el panel no presenta el número completo. El servidor vuelve a comprobar la configuración vigente en la conciliación y en la reclamación a Central One, de modo que un cambio de tarjeta en el checkout invalida la coincidencia automática anterior.

Una coincidencia exacta y única guarda `credit_verified_at`, vincula el evento a un solo pedido, deja `payment_confirmation_source='transfermovil'` y mueve el pedido a `processing`. El envío a Central One se realiza en una cola separada, con clave de idempotencia estable y controles de producto, región, jugador, precio y comprobante. Un aviso no puede consumirse por dos pedidos.

No se debe enviar dinero real para las pruebas de desarrollo. Los fixtures y comprobaciones de esta etapa usan datos sintéticos. La migración se aplicó solo a Supabase staging; no se desplegó en producción.

## Desarrollo BANDEC — seguimiento técnico (24/12/2026)

- Rama de trabajo: `feature/transfer-cup-bandec-auto-confirm-v1`, separada de `main`.
- Migración de staging `20261224223434_transfer_cup_bandec_auto_confirmation_and_dispatch`: la función privada `transfer_cup_current_receiver_account()` interpreta la cuenta/tarjeta activa de checkout y devuelve solo huella SHA-256, últimos cuatro y `BANDEC`.
- El alta de una tarjeta autorizada rechaza números cuya huella no coincida con la configuración activa del checkout.
- La reconciliación compara destinatario actual, lista BANDEC, importe, referencia, teléfono y pedido único. Solo un evento con todos los datos completos y válidos confirma pago.
- Nueva RPC `claim_central_one_transfer_cup_order` valida de nuevo el evento y el pedido antes de reservar el despacho.
- La función `central-one-order` incorpora una cola de despacho para pagos Transferencia CUP confirmados, usando la sincronización periódica existente.
- El panel de pruebas identifica explícitamente BANDEC y distingue tarjeta no coincidente.
- No hay tarjetas ni eventos reales cargados en staging. Producción continúa intacta.
