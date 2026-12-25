# Investigación — Transferencias CUP y avisos de crédito en Cuba

**Fecha de revisión:** 25-12-2026  
**Proyecto:** Tienda El Castillo  
**Alcance:** transferencias de clientes a la cuenta bancaria receptora de la tienda; remitentes de notificaciones y valor probatorio.

## Conclusión ejecutiva

PAGOxMOVIL no es el remitente universal de todas las vías de transferencia en CUP: es el remitente documentado de Transfermóvil, mientras que EnZona utiliza su propio nombre como remitente. Para Tienda El Castillo, el propietario decidió confiar operativamente en el aviso entrante PAGOxMOVIL de Transfermóvil, siempre que supere las comprobaciones exactas del servidor. EnZona se añadirá cuando llegue una muestra real. Kiosco Bandec existe como canal opcional, pero no será requisito del flujo.

BANDEC recomienda consultar el saldo y las últimas operaciones como control adicional; el propietario conoce por experiencia que los avisos PAGOxMOVIL recibidos hasta ahora han coincidido con abonos reales. Por decisión del negocio, el aviso se usará como confirmación operativa por transacción cuando coincidan remitente/formato, cuenta destinataria, importe, referencia única y un solo pedido elegible. La revisión de «Últimas Operaciones» será periódica, no un requisito previo para cada recarga. Esta es una decisión operativa basada en la experiencia de la tienda, no una garantía bancaria absoluta.

## Vías y avisos localizados

| Vía / plataforma | Operación CUP relevante | Remitente / canal del aviso al receptor | Alcance y límites conocidos |
|---|---|---|---|
| Transfermóvil | Transferencia a tarjeta/cuenta y pagos de comercio/QR | SMS con remitente `PAGOxMOVIL` | Transfermóvil indica que sus notificaciones salen por ese remitente. En la práctica, el aviso al teléfono del beneficiario depende de que el pagador informe ese número. BANDEC recomienda revisar los movimientos de la cuenta como control adicional; el propietario ha decidido confiar en el aviso por operación cuando todas las coincidencias estrictas se cumplen. |
| EnZona | Transferencia a tarjeta y pago por QR | SMS desde el nombre `EnZona`, no desde un número móvil | EnZona documentó SMS para transferencias a tarjeta y pagos QR. Una investigación de elTOQUE describe los SMS al receptor como originados por EnZona y que expresan el monto entrante. Se necesita una muestra real para conocer el formato completo y los campos exactos. |
| Kiosco Bandec | Transferencias bancarias recibidas/enviadas, pagos desde EnZona, Transfermóvil y Kiosco Bandec, depósitos y otros movimientos | Alerta bancaria configurable por SMS o correo | BANDEC documenta que el Kiosco permite seleccionar los tipos de operaciones y el canal de notificación. El banco también permite toDus como canal de notificación de movimientos. No se verificó públicamente el identificador exacto del remitente SMS ni el texto de los avisos; hacen falta muestras reales. |
| Virtual Bandec / canales web bancarios | Operaciones y pagos de cuenta realizados desde el canal web | Pueden quedar cubiertos por las notificaciones de movimientos configuradas en Kiosco Bandec | El aviso debe proceder de la alerta bancaria configurada, no de una captura del pagador. El formato exacto sigue pendiente de muestra. |
| Banca Remota y otras aplicaciones bancarias alternativas | Transferencias desde aplicaciones o interfaces alternativas | No se encontró un remitente SMS común y estandarizado al receptor | Fuentes consultadas describen que algunas aplicaciones alternativas no generan SMS al receptor. No debe aceptarse una captura o mensaje del teléfono del pagador como confirmación. |
| MiTransfer | Transferencias del monedero móvil | No se clasificó como transferencia bancaria directa | Transfermóvil explica que MiTransfer funciona como alternativa que no usa bancos como intermediario. El comportamiento concreto de notificación al receptor para cada variante requiere una muestra antes de habilitarlo. |

## Fuentes consultadas

1. **Banco Central de Cuba / Transfermóvil Oficial:** confirma que las notificaciones de Transfermóvil usan el remitente PAGOxMOVIL.  
   https://t.me/s/bancocentral_1997/3802

2. **Banco de Crédito y Comercio (BANDEC):** advierte expresamente que el SMS PAGOxMOVIL enviado al número que indicó el pagador no constituye confirmación de que el dinero ya se acreditó en la cuenta beneficiaria; recomienda consultar saldo, últimas operaciones o estado de cuenta en Transfermóvil/Kiosco Bandec.  
   https://t.me/s/Bandec97?q=%23Transferm%C3%B3vil

3. **EnZona, canal de la plataforma:** identifica SMS para transferencias a tarjeta y pagos por QR.  
   https://t.me/s/EnZonaBX?before=2199

4. **elTOQUE, 24-02-2025:** describe que los SMS al receptor provienen de EnZona, no de un número telefónico, y expresan el monto entrante; recomienda verificar los movimientos de la cuenta.  
   https://eltoque.com/como-evitar-estafas-mediante-pagos-electronicos-a-negocios-privados-en-cuba

5. **BANDEC:** documenta las notificaciones de Kiosco Bandec para transferencias entrantes/salientes, operaciones de EnZona, Transfermóvil y Kiosco, depósitos y otros movimientos, con entrega por SMS o correo.  
   https://t.me/s/Bandec97/32548

6. **BANDEC:** documenta toDus como canal alternativo para recibir notificaciones de pagos, transferencias y movimientos de cuenta, configurado desde Kiosco Bandec.  
   https://t.me/s/Bandec97/31755

7. **Transfermóvil:** describe MiTransfer como una alternativa que no usa bancos como intermediario.  
   https://t.me/s/transfermovilcuba/1041

## Consecuencias para Tienda El Castillo

### 1. Mantener separados tres tipos de señal

- **Aviso del pagador:** PAGOxMOVIL en Transfermóvil. Por decisión del propietario, se acepta como señal operativa suficiente cuando remitente/formato, tarjeta receptora, importe, referencia única y pedido elegible coinciden exactamente.
- **Aviso de la plataforma de pago:** EnZona. Se debe reconocer como remitente separado y usar un parser independiente cuando se disponga de una muestra legítima y completa.
- **Control periódico del libro bancario:** el propietario revisará «Últimas Operaciones» de su cuenta BANDEC a intervalos regulares y comparará los créditos con los pedidos confirmados. Kiosco Bandec es opcional y no se requiere para autorizar cada pedido.

### 2. Política de confirmación aprobada por el propietario

La migración `20261225013825_hold_transfer_cup_for_bank_ledger_verification.sql` representó una barrera temporal de seguridad. El propietario decidió después confiar en el SMS PAGOxMOVIL por operación y usar las comprobaciones exactas ya implementadas como condición de confirmación. La migración nueva `20261225020330_trust_pagoxmovil_notice_with_periodic_audit.sql` restaura la conciliación automática al cumplir las reglas de remitente/formato, cuenta receptora, importe, referencia y pedido elegible. El historial conserva ambas decisiones y la migración nueva reemplaza el comportamiento de la barrera.

La revisión manual de «Últimas Operaciones» queda como control periódico de diferencias, no como requisito para cada recarga. Kiosco Bandec no se configurará ni se necesitará para este flujo.

### 3. EnZona y Kiosco Bandec: no adivinar formatos

No se añadirá un parser basado únicamente en un título de notificación o en una cantidad. Antes de automatizar, se necesita verificar en el teléfono receptor:
- nombre exacto del remitente/identificador de Android;
- texto completo del aviso;
- cuenta/tarjeta receptora o últimos cuatro dígitos;
- importe y moneda;
- referencia única, si existe;
- fecha/hora de la operación y cualquier estado de completado/fallido.

La tienda debe ocultar números completos de tarjetas/cuentas, teléfonos personales y datos de clientes antes de compartir las muestras. Se conserva el texto estructural necesario para validar un parser, sin publicar credenciales ni datos completos.

### 4. Estado actual del lector

La versión Android 0.4.0 solo reconoce títulos ETECSA y PAGOxMOVIL. No reconoce todavía EnZona ni las notificaciones de Kiosco Bandec/toDus. El remitente EnZona y el canal de BANDEC ya quedaron documentados, pero su implementación espera muestras reales. El APK CI sigue siendo de diagnóstico y no release firmado.

## Pendientes específicos

1. Recibir una muestra real del SMS EnZona del teléfono receptor y definir su parser estricto.
2. Aplicar la migración de confianza PAGOxMOVIL en staging y verificar el despacho con datos sintéticos, sin compras reales.
3. Establecer una revisión periódica de «Últimas Operaciones» frente al registro de pedidos, documentando diferencias y reclamaciones si las hubiera.
4. Probar avisos anteriores/posteriores al pedido, retrasos, duplicados, teléfono opcional, referencias incorrectas, importes distintos y reintentos.
5. Probar físicamente el lector en el Redmi Note 13. Kiosco Bandec no es un requisito.

---


## Distinción adicional: dos clases de SMS PAGOxMOVIL

La documentación oficial de Transfermóvil y BANDEC muestra que PAGOxMOVIL puede entregar al menos dos clases de mensajes con distinto valor:

1. **Aviso de operación iniciado por el pagador:** cuando el ordenante activa la notificación adicional al móvil del beneficiario. No acredita por sí solo la recepción en la cuenta.
2. **Respuesta de consulta bancaria «Últimas Operaciones»:** cuando el titular consulta desde Transfermóvil las últimas diez operaciones de su propia cuenta (o su monedero), recibe un SMS de PAGOxMOVIL con la lista de movimientos. Para cada movimiento se documentan fecha, servicio (por ejemplo `TRAN`), operación (`CR` crédito / `DB` débito), importe, moneda CUP/USD y número único de transacción.

El SMS de «Últimas Operaciones» se conserva como herramienta de auditoría manual para el propietario. No se desarrollará un parser que bloquee cada pago esperando ese historial; el dueño comparará periódicamente las transacciones reflejadas por Transfermóvil con los pedidos confirmados.

**Uso acordado:** consulta manual periódica del historial para cotejar fecha, servicio `TRAN`, operación `CR`, moneda `CUP`, importe y número de transacción con el libro de pedidos. Cualquier diferencia se investigará con el banco; no se consultará el historial como condición previa de cada pedido.

Fuente oficial de estructura de «Últimas Operaciones»: https://t.me/s/bancocentral_1997/3925 y https://t.me/s/Bandec97/33322.

La migración de confianza PAGOxMOVIL posterior sustituye la barrera temporal. Los avisos PAGOxMOVIL válidos volverán a poder confirmar pedidos por coincidencia exacta; la auditoría manual periódica permanece como control del propietario.


## Validación de la barrera de seguridad (staging)

- La migración de bloqueo se aplicó en Supabase staging con versión registrada `20261225013825`, y el archivo de GitHub se alineó con ese timestamp para evitar divergencia de historial.
- Se comprobó con SQL que el guard está antes de la selección del pedido y de las escrituras que marcan `matched`/despachan.
- Los triggers de órdenes y cuentas receptoras permanecen habilitados y llaman a funciones privadas `SECURITY DEFINER`; el ingest público es `service_role` solamente. `anon` y `authenticated` no pueden ingerir eventos ni llamar directamente al conciliador privado.
- La bandeja de eventos CUP de staging permanecía vacía durante la prueba. No se ejecutó ningún pago real.


### Reconocimiento diagnóstico del historial en el lector

- Se añadió detección del título exacto `PAGOxMOVIL` cuando el cuerpo contiene los marcadores de consulta `Número de Transacción` o `Últimas Operaciones`.
- El lector solo marca `historial_págoxmovil_detectado_revision_muestra`; no persiste el cuerpo, no crea evento de pago y no acredita ni despacha.
- El parser completo de diez movimientos sigue pendiente de una muestra real. Antes de automatizar debe comprobar cada registro por separado: fecha, `TRAN`, `CR`, CUP, importe, referencia única y cuenta receptora vinculada.
