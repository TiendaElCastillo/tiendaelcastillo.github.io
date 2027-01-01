# Plan — paso guiado de pago CUP

## Archivos que se modificarán

- `index.html`: contenedor de selección CUP, encabezado de la pantalla de pago, estado de vista guiada y transiciones/foco.
- `assets/checkout-reliability.css`: estilo responsivo del encabezado, botón «Cambiar método» y anclas de desplazamiento.
- `sw.js`: renovar shell y versión de la hoja de checkout para instalaciones PWA existentes.
- `tests/checkout-reliability.test.cjs` y cualquier prueba de caché que espere versiones antiguas: regresión del flujo y expectativas actualizadas.

## Tareas (TDD)

1. **RED — contrato del paso guiado.** Añadir una prueba que falle mientras no exista el contenedor de selección, el encabezado con el nombre dinámico, la acción de volver y el estado que oculta el selector solo para CUP. Verificar en CI la falla esperada antes de escribir el comportamiento.
2. **GREEN — estructura sin duplicar formularios.** Envolver los selectores en `checkoutPaymentChooser`; colocar un encabezado dentro de `checkoutPaymentDetails` con nombre del método y botón «Cambiar método». Mantener un solo juego de campos e IDs.
3. **GREEN — transiciones.** Introducir estado `checkoutCupPaymentStepOpen`. Al seleccionar un submétodo CUP listo, actualizar el método existente, abrir el panel y desplazar/enfocar su título. El botón de volver reabre el selector sin borrar campos. Si se escoge otro submétodo, se conserva el borrado que ya aplica `chooseTransferCupSubmethod`. Cerrar el paso al salir hacia «Cuenta».
4. **Polish responsive.** Mostrar instrucciones y datos de pago antes de los campos de remitente/referencia. Estilizar encabezado y botón con la identidad existente, objetivos táctiles ≥44 px, foco visible, scroll-margin y movimiento reducido.
5. **PWA y pruebas.** Versionar CSS checkout y shell, actualizar las pruebas de caché afectadas, añadir assertions de orden/visibilidad/transiciones y correr todas las pruebas del workflow `checkout-reliability.yml`.
6. **Revisión y despliegue.** Revisar diff, CI de tienda y PostgreSQL 17, auditoría sintética escritorio/móvil y evidencia de cero escrituras/despachos. Fusionar el PR aprobado; verificar Pages y que mantenimiento siga activo.
7. **Memoria.** Registrar rama, PR, commits, pruebas, Pages, cualquier límite y evidencia en Obsidian/GitHub.

## Controles que no se deben modificar

Validación de cuenta/ID; método principal bloqueado; reglas de disponibilidad y configuración de cada submétodo; sender phone solo donde corresponde; longitud/obligatoriedad de cada referencia; captura y privacidad; reglas de conciliación; idempotencia y bloqueo de pedido; envío seguro a Storage; validación de backend y despacho.
