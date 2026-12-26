# Procedimiento de control periódico — Transferencias CUP por PAGOxMOVIL

**Proyecto:** Tienda El Castillo  
**Decisión del propietario:** 25-12-2026  
**Objetivo:** confirmar pedidos automáticamente con avisos entrantes PAGOxMOVIL y revisar periódicamente que los créditos coincidan con los movimientos de la cuenta BANDEC.

## 1. Regla de confirmación por pedido

El aviso PAGOxMOVIL se acepta como señal operativa de pago únicamente cuando se cumplen todas estas condiciones:

1. El título/remitente es exactamente `PAGOxMOVIL` y procede de la aplicación SMS predeterminada del teléfono emparejado.
2. El mensaje corresponde a una transferencia entrante; los mensajes salientes, incompletos o de otro formato se rechazan.
3. La tarjeta/cuenta destinataria que trae el aviso coincide por hash y últimos cuatro dígitos con la tarjeta BANDEC configurada actualmente en el checkout y registrada como autorizada.
4. La moneda es CUP y el importe coincide exactamente con `orders.price`, calculado por el servidor.
5. El Nro. de Transacción coincide exactamente con el del pedido y no fue consumido antes.
6. Existe un único pedido abierto y no consumido compatible. Si hay más de un candidato, el evento queda `ambiguous`, con auditoría y sin confirmar ni despachar ningún pedido. Nunca se selecciona el más antiguo. Los pedidos históricos con `payment_submethod IS NULL` se interpretan como Transfermóvil; los submétodos EnZona, MiTransfer e Hipone quedan excluidos de PAGOxMOVIL.
7. El pedido ya tiene la captura almacenada realmente en el bucket privado y el ID del jugador validado.
8. El pedido no está pagado, procesándose, entregado, vinculado a otro evento ni enviado anteriormente a Central One.
9. Si el aviso y el pedido incluyen el teléfono del ordenante, ambos valores deben coincidir. La ausencia del teléfono en el SMS o en el pedido no bloquea por sí sola la conciliación.

Cuando todo coincide, el evento y el pedido se confirman en una misma transacción protegida. El pedido pasa a la cola idempotente de Central One. La entrega solo se presenta como completada cuando el proveedor devuelve `completed`.

## 2. Revisión periódica de «Últimas Operaciones»

La consulta del historial bancario no es requisito previo de cada compra. Es un control operativo del propietario para detectar diferencias entre los avisos recibidos, los pedidos confirmados y los movimientos de la cuenta.

**Frecuencia recomendada:** al cierre de cada día con transferencias; si el volumen es bajo, cada 2–3 días como máximo.

En Transfermóvil, consultar las últimas operaciones de la tarjeta/cuenta BANDEC receptora de la tienda y comparar los créditos con el registro de pedidos:

- Servicio: `TRAN`.
- Operación: `CR` (crédito; no `DB`).
- Moneda: `CUP`.
- Importe: debe coincidir con el aviso y el pedido.
- Número de transacción: debe coincidir exactamente y ser único.
- Fecha/hora: debe ser compatible con el momento del pago.

Registrar la fecha de revisión, cuántos créditos se compararon y cualquier diferencia. No guardar ni compartir números completos de cuentas o tarjetas.

## 3. Qué hacer si aparece una diferencia

1. No borrar ni modificar manualmente el evento o pedido para ocultar la diferencia.
2. Anotar la referencia, importe, fecha aproximada y últimos cuatro dígitos de la cuenta; ocultar los demás datos personales.
3. Comprobar si el movimiento aparece después en las operaciones recientes o si fue devuelto/revertido.
4. Si continúa sin aparecer, contactar a BANDEC para solicitar aclaración de esa transacción.
5. Registrar la respuesta del banco y resolver el caso del cliente conforme a la evidencia. No efectuar devoluciones ni recargas duplicadas basándose solo en una suposición.

## 4. EnZona y Kiosco Bandec

- **EnZona:** queda pendiente de una muestra real del SMS que recibe el teléfono de la tienda. Cuando el propietario comparta el ejemplo, se implementará un parser independiente. No se deducirá el formato por analogía con PAGOxMOVIL.
- **Kiosco Bandec:** servicio opcional de notificaciones bancarias. No hace falta contratarlo, configurarlo ni utilizarlo para el flujo acordado.
- **Últimas Operaciones:** puede servir para la revisión manual periódica, pero no habrá un parser obligatorio que bloquee cada pedido esperando ese historial.

## 5. Seguridad y límites

La decisión de confiar en PAGOxMOVIL se basa en la experiencia operativa del propietario. El lector no acepta cualquier notificación con esa palabra: valida aplicación SMS predeterminada, remitente, formato, firma del dispositivo, importe, cuenta, referencia, unicidad del pedido y evidencia de checkout. El SMS sigue siendo una notificación, no una firma criptográfica bancaria.

No se hacen pagos artificiales para probar. La rama de desarrollo y Supabase staging se prueban con datos sintéticos; producción requiere autorización expresa y pruebas controladas.
