# Marcas de métodos CUP

Iconos locales optimizados para que el checkout y el panel administrativo no dependan de servidores externos para mostrarlos.

- `transfermovil.svg`: reproducción vectorial del símbolo de flechas verde/azul que ETECSA publica en su ficha oficial de Transfermóvil: https://www.etecsa.cu/es/aplicaciones/transfermovil (imagen oficial: https://www.etecsa.cu/sites/default/files/aplicaciones/190x190.jpg).
- `enzona.svg`: recreación vectorial del distintivo azul asociado a la aplicación oficial EnZona. Referencias del titular XETID: canal oficial @EnZonaBX (https://t.me/s/EnZonaBX) y publicación de descarga en Apklis (https://www.apklis.cu/es/application/cu.xetid.apk.enzona). El recurso SVG local no es el binario original de XETID.
- `mitransfer.svg`: símbolo de monedero recreado a partir de la identidad visual que ETECSA publica para Bolsa MiTransfer en https://www.etecsa.cu/es/personas/transfermovil/monedero. Referencia gráfica de ETECSA: https://www.etecsa.cu/sites/default/files/2026-01/Monedero-MiTransfer.-Web-ETECSA_1.jpg.
- `iphone-device.svg`: pictograma neutro de un teléfono para el método visible como «iPhone». No es un logotipo de Apple ni de una aplicación bancaria; el proceso y la app exactos todavía no están validados. El ID interno `hipone` se conserva temporalmente para no romper configuraciones ni pedidos históricos.

Nota: los tres primeros son reproducciones SVG locales basadas en la identidad gráfica publicada por sus titulares, no los ficheros binarios originales descargados de los servidores. Se mantienen en local para disponibilidad y caché offline. En esta sesión no fue posible transferir los originales a GitHub desde el entorno de trabajo; por eso se evita afirmar que los binarios oficiales estén descargados. Hipone continúa pendiente de una fuente oficial verificable.


## Guías visuales de comprobantes

Los SVG de `../payment-guides/` son ilustraciones propias y esquemáticas, no capturas reales ni pantallas oficiales de las aplicaciones. Transfermóvil y EnZona tienen guías basadas únicamente en los datos que el checkout ya solicita y en la evidencia conocida. Las plantillas de MiTransfer e iPhone indican que los pasos reales siguen pendientes de validación; ambos métodos permanecen bloqueados para clientes.

La captura del cliente es obligatoria para los cuatro submétodos CUP, pero nunca se toma por sí sola como prueba de que los fondos llegaron a la cuenta de la tienda. EnZona requiere verificación independiente del abono antes de autorizar. El identificador interno heredado `hipone` continúa almacenado por compatibilidad; el nombre visible es «iPhone».
