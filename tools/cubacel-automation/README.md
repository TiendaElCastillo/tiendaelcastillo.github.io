# Conciliación de saldo móvil: reglas iniciales

Esta lógica es una prueba local del dominio; no está conectada todavía con la web, Supabase ni el proveedor de recargas.

## Cronología que debe respetar

El cliente conserva el flujo actual: transfiere primero el saldo y después envía el pedido con los datos y la captura. El pedido puede crearse 2–3 minutos después de la transferencia. El SMS de ETECSA puede publicarse 1–3 minutos después de la transferencia, así que el aviso puede llegar antes o después de que el pedido entre en `payment_review`.

Por eso, el backend final no puede limitarse a buscar pedidos cuando llega el SMS y olvidarse si aún no existe uno. Debe guardar eventos ETECSA sin pedido asociado y conciliar en los dos sentidos:

- al llegar un SMS válido, buscar pedidos ya enviados;
- al entrar un pedido móvil en revisión, buscar SMS recientes que aún no estén usados.

La ventana inicial de esta prueba es de **6 minutos a cada lado de la hora de publicación de la notificación**. Es un margen de diseño para las diferencias observadas por el propietario, no una afirmación de que ETECSA garantice ese tiempo. Se ajustará con evidencia de funcionamiento real antes de producción.

## Reglas de coincidencia

- Aplicación emisora del aviso: la aplicación SMS predeterminada del teléfono.
- Título/remitente: exactamente `ETECSA`.
- Texto: empieza por `Usted ha recibido`, importe en CUP y `del numero` seguido de ocho dígitos.
- `Usted ha transferido` siempre se descarta.
- El número y el importe deben coincidir exactamente con el pedido.
- Solo entran en conciliación pedidos directos `Saldo móvil` que ya estén en `payment_review`, tengan captura guardada correctamente y tengan el ID de jugador validado.
- El pedido debe haberse creado dentro de la ventana de tiempo.
- Una sola coincidencia puede avanzar. Cero coincidencias queda pendiente para intentar de nuevo cuando llegue el otro lado del flujo; más de una coincidencia pasa a revisión y nunca se adivina.
- El evento ETECSA debe tener una huella única y solo puede consumirse una vez. La implementación de esa restricción todavía pertenece al backend pendiente.

## Lo que falta antes de confirmar pagos o enviar recargas

1. Probar que el Redmi muestra el aviso completo.
2. Persistir los eventos SMS en Supabase de pruebas, incluidos los que llegan antes de que exista un pedido.
3. Hacer la conciliación de forma atómica e idempotente en el servidor.
4. Conectar una orden conciliada con el flujo de despacho del proveedor sin simular una aprobación de administrador.
5. Probar duplicados, ambigüedad, reconexión del teléfono, retrasos y fallos del proveedor en un entorno aislado.

No eliminar la captura, no cambiar el checkout, no modificar precios y no aprobar pagos desde el navegador.
