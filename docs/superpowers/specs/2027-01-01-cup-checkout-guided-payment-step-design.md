# Diseño — paso guiado de pago para Transferencia CUP

Fecha: 2027-01-01
Base de producción: `ce8b23735e4055ffede539ff40d3f8b799968954`
Rama: `feature/cup-checkout-guided-payment-step-20270101`

## Intención

Cuando una persona compra y elige **Transferencia CUP**, debe poder escoger Transfermóvil, EnZona, Bolsa MiTransfer o iPhone y, al tocar uno, llegar inmediatamente a una pantalla de pago clara. El problema actual es que la selección y el formulario completo están en una misma página larga; en móvil los campos y el comprobante quedan muy lejos de la selección y el cliente debe descubrirlos desplazándose.

## Experiencia propuesta

1. En el paso «Pago» se muestran el método principal ya elegido y las cuatro tarjetas CUP disponibles.
2. Al escoger un submétodo configurado, la zona de selección se sustituye por una pantalla titulada «Realiza tu pago con [método]».
3. La pantalla empieza mostrando el resumen de la compra y los datos/instrucciones del destinatario y del importe. Después aparecen solo los campos que ese submétodo exige, la captura, los términos, el aviso de seguridad y el botón de envío que ya existen.
4. Un botón «Cambiar método» vuelve a las cuatro tarjetas. Si vuelve al mismo método, conserva lo que había escrito; al escoger otro, se mantiene la limpieza de campos que ya realiza la lógica actual.
5. La transición desplaza y enfoca el encabezado de la pantalla nueva de forma accesible, respetando la preferencia de movimiento reducido.

## Enfoques considerados

- **Acordeón bajo las tarjetas:** conserva selección y formulario juntos. Se descarta porque mantiene una página larga y el cliente tendría que seguir desplazándose para completar los datos.
- **Paso guiado dentro del checkout (elegido):** selector y formulario son dos vistas de la misma etapa. Tras elegir, se muestra solo el panel de pago y existe una acción de regreso. Encaja con el stepper y con el formulario que ya existe; no duplica datos ni controles.
- **Ventana modal:** se descarta porque el formulario completo, la carga de captura y los términos necesitan espacio; una modal sería incómoda en teléfonos y añadiría un contexto de foco complejo.

## Alcance y límites

- Solo cambia la presentación del flujo **Transferencia CUP** en el checkout de compra de juegos.
- El paso se aplica a los cuatro submétodos: Transfermóvil, EnZona, Bolsa MiTransfer e iPhone/Banca Remota.
- Reutiliza los elementos e identificadores existentes del formulario. Las instrucciones dinámicas deben aparecer antes de los campos que se completan después de pagar.
- No cambia precios, tasas, importes, métodos disponibles, referencias, teléfonos, capturas obligatorias, consentimiento, textos de seguridad, aprobación automática/manual, carga de archivos, orden, validación, Supabase, RPC, Edge Functions ni Central One.
- Saldo móvil, USDT y Coronas conservan el flujo actual.
- Modo mantenimiento permanece activo.

## Verificación

Pruebas estáticas del DOM y de la transición de vista; suite de checkout/SEO completa; CI PostgreSQL 17 existente; auditoría visual sintética de escritorio y móvil con cuenta y pedidos ficticios, sin escrituras reales ni despacho a proveedores.
