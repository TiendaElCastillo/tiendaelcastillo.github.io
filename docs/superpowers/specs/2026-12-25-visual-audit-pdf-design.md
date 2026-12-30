# Diseño: informes visuales PDF automáticos de Tienda El Castillo

**Fecha:** 25-12-2026  
**Estado:** diseño aprobado por el propietario mediante la instrucción de investigar, agrupar capturas en documentos y comenzar la preparación.  
**Rama de trabajo:** `feature/visual-audit-pdf` (creada desde el `main` actual).  
**Producción:** sin cambios.

## Propósito

Permitir que ChatGPT inspeccione periódicamente la apariencia real de Tienda El Castillo sin que el propietario tenga que enviar capturas ni vídeos. Para respetar el límite operativo de lectura de documentos indicado por el propietario, cada revisión entrega seis documentos PDF temáticos, cada uno con múltiples capturas.

## Resultado que verá el propietario

Un único artefacto de GitHub Actions contendrá:
1. `01-portada-y-catalogo.pdf`
2. `02-free-fire-y-booyah.pdf`
3. `03-mobile-legends.pdf`
4. `04-otros-juegos.pdf`
5. `05-pagos-y-seguimiento.pdf`
6. `06-marca-y-canales.pdf`
7. `resumen-visual.json`

Cada PDF tendrá una portada/resumen y páginas de capturas con nombre de página, URL, fecha/hora, viewport y posición de scroll. Se capturan vistas de escritorio y móvil, recorriendo las páginas en fragmentos para que el documento no contenga una única imagen excesivamente larga. El resumen agrega errores de consola, solicitudes fallidas y respuestas HTTP anómalas, sin registrar query strings ni datos sensibles. Los abortos intencionales de los bloqueos no se contabilizan como fallos de red ni consola.

## Enfoques considerados

### A. Playwright + GitHub Actions + artefacto privado de workflow (elegido)

El repositorio de la tienda es público. GitHub confirma que los runners estándar son gratuitos en repositorios públicos. El conector GitHub disponible en ChatGPT permite listar y descargar artefactos de Actions, y después se pueden materializar/leer los PDF desde las herramientas de archivos. No exige otro proveedor ni una computadora del propietario.

Limitación de coste: el almacenamiento de artefactos del plan Free está limitado a 500 MB compartidos con GitHub Packages. Para proteger el coste, usar capturas JPEG comprimidas, no incluir imágenes sueltas en el artefacto, retención de 14 días y un límite de tamaño total del informe. No usar runners grandes.

### B. Browserless Free

Tiene 1.000 unidades mensuales (aprox. 8 horas), dos navegadores simultáneos y sesiones máximas de 2 minutos. Requiere una cuenta y token de un proveedor externo. Sus peticiones se detienen al agotar la cuota Free. No aporta ventaja suficiente sobre Actions y añade una dependencia.

### C. Navegador manual o capturas locales

Requeriría que el propietario abra el sitio, use otra aplicación o comparta capturas. Contradice la meta de no enviar imágenes y no ofrece ejecución desatendida.

## Arquitectura aprobada

- Playwright Python con Chromium headless.
- Python y dependencias fijadas por versión: Playwright 1.66.1, ReportLab 5.2.0 y Pillow 13.0.0 (versiones consultadas en PyPI el 25-12-2026).
- GitHub Actions en runner estándar `ubuntu-latest`.
- Primer disparo de prueba: push a esta rama feature. Después, workflow_dispatch y programación semanal cuando el workflow esté en la rama por defecto, tras aprobar la integración.
- Captura de cada página pública en escritorio (1365 × 900) y móvil (390 × 844), en fragmentos superpuestos, con un máximo de 16 capturas por ruta y viewport mientras se recorre el scroll.
- Un generador construye seis PDF legibles, con una imagen por página de informe, metadatos y resumen. Las capturas JPEG temporales se eliminan tras incrustarse en los PDF.
- `actions/upload-artifact@v4` guarda PDFs y resumen con retención de 14 días. ChatGPT usa el conector GitHub para encontrar y descargar el ZIP del artefacto y la herramienta Files para materializar y leer los PDF.
- Tamaño máximo esperado/configurado del conjunto: 40 MB. Si supera el máximo, el proceso falla explícitamente y no intenta elevar cuota.
- Sin servicio externo, token propio, suscripción, runner de pago ni uso de GitHub Pages para publicar informes.

## Seis grupos de documentos

1. Portada y catálogo: SPA principal y landing general de recargas.
2. Free Fire y Booyah: recarga Free Fire y pase Booyah.
3. Mobile Legends: recarga y pases.
4. Otros juegos: Blood Strike, PUBG Mobile y Arena Breakout.
5. Pagos y seguimiento: guía para pagar y consulta de estado.
6. Marca y canales: sobre la tienda y canal oficial de WhatsApp.

Todas las páginas se capturan tanto en móvil como escritorio.

## Seguridad y límites

- Solo páginas públicas y estado de visitante sin iniciar sesión en la primera versión.
- No usar cuentas reales, credenciales, capturas de pagos ni datos de clientes.
- No pulsar acciones que creen usuarios, pedidos, depósitos, compras o pagos.
- No acceder al panel administrativo.
- No escribir datos en Supabase ni cambiar el sitio.
- Permitir solo HTTP GET, HEAD y OPTIONS; bloquear POST, PUT, PATCH y DELETE para todas las solicitudes.
- Bloquear endpoints de eventos de PostHog y Google Analytics, sin impedir la descarga de los scripts estáticos necesarios para dibujar la interfaz.
- Registrar las solicitudes bloqueadas de forma segura y sin query strings.
- Sanitizar errores/red de manera que el JSON no guarde parámetros de consulta, cookies, headers, tokens ni bodies.
- Los PDFs son artefactos de Actions con acceso autenticado; no publicar capturas en la web ni en GitHub Pages.
- No asegurar que un flujo privado se revisó mientras no exista cuenta de staging de pruebas segura y autorizada.
- La captura visual no sustituye las pruebas funcionales, accesibilidad con lector de pantalla ni validación física.

## Aceptación

- Se generan exactamente seis PDF no vacíos, cada uno con varias capturas cuando la página lo permite.
- Se incluyen todos los 13 destinos públicos documentados, con vista móvil y de escritorio.
- Las imágenes de cada página PDF son legibles y cada página está identificada.
- Se crea `resumen-visual.json` sin credenciales ni query strings.
- Los errores de una URL no impiden generar los demás informes, pero quedan claramente señalados.
- El ZIP del artefacto queda por debajo de 40 MB y con retención de 14 días.
- ChatGPT puede descargar el artefacto, extraerlo y leer visualmente los PDF.
- Ninguna modificación llega a `main`, GitHub Pages, Supabase o producción durante esta fase.
