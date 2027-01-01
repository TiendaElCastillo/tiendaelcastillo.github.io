# Recarga de Coronas: selección clara de método y aplicación

## Objetivo
Ordenar la primera pantalla del asistente de recarga de Coronas para que se entienda tan rápido como la selección de pago al comprar un juego: elegir método, elegir aplicación cuando aplique y luego indicar importe.

## Experiencia
- Mantener el diálogo y el asistente de tres etapas existentes.
- Paso 1 presenta tres pestañas compactas basadas únicamente en los métodos que están configurados y disponibles: Transferencia CUP, Saldo móvil y USDT.
- Las pestañas reutilizan los iconos SVG inline del selector de pago de juegos; no se incorporan imágenes ni iconos decorativos nuevos.
- Al seleccionar Transferencia CUP aparece una segunda fila de pestañas con las aplicaciones CUP configuradas: Transfermóvil, EnZona, Bolsa MiTransfer e iPhone/Banca Remota.
- El panel activo identifica claramente la pestaña actual con aria-selected, aria-controls, role=tabpanel, etiquetas y navegación por teclado.
- Después de seleccionar método/aplicación aparecen, por separado, equivalencia dinámica, importe mínimo, condición de acreditación/revisión y cantidad a recargar.
- El importe continúa usando la tasa y mínimo configurados por wallet_settings, y la vista previa de Coronas continúa siendo dinámica.
- El paso 2 conserva instrucciones de destino, campos condicionales, captura obligatoria, aviso de seguridad y envío de solicitud.
- El paso 3 conserva la confirmación y el enlace al historial.

## Reglas funcionales protegidas
- No se cambian métodos disponibles, configuración, destinos, precios ni tasas.
- Transfermóvil y Saldo móvil solo se acreditan automáticamente si existe un aviso firmado que coincide de forma exacta y única; si no, revisión manual.
- EnZona, MiTransfer, iPhone/Banca Remota y USDT permanecen manuales. Esta tarea no habilita ningún método.
- La captura de pago sigue siendo obligatoria.
- El bono de primera recarga del 3 % se mantiene una sola vez; la recompensa de referido del 5 % no cambia.
- Se preservan snapshots, solicitudes pendientes, bloqueo de duplicados, idempotencia, validación y autorización administrativa.
- No se crean pedidos, depósitos, transferencias ni pagos de prueba, ni se invoca despacho/Central One.

## Accesibilidad y diseño
- Navegación de pestañas por flechas, Home y End.
- Estados seleccionados y actuales expresados mediante texto y atributos ARIA, no solo color.
- Foco visible; botones táctiles cómodos; sin desplazamiento horizontal en móvil.
- Respeto a prefers-reduced-motion.
- Mantener identidad azul/blanca y los componentes existentes de la tienda.
