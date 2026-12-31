# Configurar recuperación de contraseña con el Gmail oficial

Este documento prepara la configuración de SMTP para Supabase Auth. No incluyas la contraseña normal de Gmail, la contraseña de aplicación ni tokens de Supabase en GitHub, Obsidian, capturas o mensajes.

**Remitente oficial confirmado:** `tiendaelcastillo.recargas@gmail.com`. Proyecto Supabase de producción verificado: `Tienda-El-Castillo` (`kfllglkfncebpknnugnx`). El proyecto `Tienda-El-Castillo-Pruebas` es solo para pruebas; no configures ahí el remitente de producción.

## Valores de SMTP

En el proyecto Supabase de producción de Tienda El Castillo:

1. Abre Authentication → SMTP Settings.
2. Activa el envío SMTP personalizado.
3. Introduce estos valores cuando el propietario confirme la dirección oficial:

| Campo de Supabase | Valor |
|---|---|
| Sender email address | tiendaelcastillo.recargas@gmail.com |
| Sender name | Tienda El Castillo |
| SMTP host | smtp.gmail.com |
| SMTP port | 465 |
| SMTP username | La dirección Gmail oficial completa |
| SMTP password | Contraseña de aplicación de Google (no la contraseña normal) |

Se recomienda el puerto 465 con SSL. Google también admite el puerto 587 con STARTTLS; no configures ambos a la vez.

## Preparar la cuenta de Google

Google exige la verificación en dos pasos para generar contraseñas de aplicación. En la cuenta Gmail oficial:

1. Abre la configuración de Seguridad de la cuenta de Google.
2. Activa la verificación en dos pasos si aún no está activada.
3. Abre la sección Contraseñas de aplicaciones.
4. Crea una contraseña para un servicio identificado como «Supabase Tienda El Castillo».
5. Copia el código de 16 caracteres y úsalo únicamente en el campo SMTP password del Dashboard de Supabase.
6. No lo guardes en archivos ni lo compartas en el chat. Google solo permite consultar el código cuando lo genera; puede crearse otro y revocarse el anterior.

La opción de contraseñas de aplicación puede no estar disponible en cuentas con Protección avanzada, cuentas administradas por una organización o ciertos métodos de verificación.

## Plantilla del correo de recuperación

En Authentication → Email Templates → Reset Password:

**Asunto recomendado**

Restablece tu contraseña de Tienda El Castillo

**Cuerpo HTML recomendado**

<h2>Recupera el acceso a tu cuenta</h2>
<p>Recibimos una solicitud para cambiar la contraseña de tu cuenta de Tienda El Castillo.</p>
<p><a href="{{ .ConfirmationURL }}">Crear una contraseña nueva</a></p>
<p>Este enlace es de un solo uso y puede caducar. Si no solicitaste este cambio, puedes ignorar este mensaje; tu contraseña no cambiará.</p>
<p>Saludos,<br>Equipo de Tienda El Castillo</p>

No elimines ni sustituyas la variable {{ .ConfirmationURL }}: contiene el enlace de verificación generado por Supabase Auth.

## URL de retorno autorizada

En Authentication → URL Configuration, conserva como Site URL:

https://tiendaelcastillo.github.io

En Redirect URLs, asegúrate de permitir exactamente:

https://tiendaelcastillo.github.io/

El frontend solicita ese retorno desde la URL actual de la SPA. No se necesita un endpoint nuevo ni una Edge Function.

## Protección del registro

No actives «Confirm email» para resolver el envío SMTP. La decisión permanente del proyecto es permitir el registro sin confirmación de Gmail. Configurar SMTP personalizado permite enviar los mensajes de recuperación sin cambiar esa política.

## Comprobaciones posteriores

- Verifica que el remitente visible sea «Tienda El Castillo» y la dirección sea el Gmail oficial.
- Comprueba que el correo llegue a Recibidos; revisa Spam/Promociones si no aparece.
- Abre el enlace desde un navegador móvil y otro de escritorio si es posible.
- Comprueba que aparece la pantalla «Crea una contraseña nueva».
- Verifica que contraseñas de menos de 8 caracteres y contraseñas que no coinciden sean rechazadas.
- Comprueba con una cuenta de prueba controlada que la contraseña nueva permite iniciar sesión.
- Comprueba que no se envía un correo de confirmación al registrarse.

No se debe probar restableciendo la contraseña de la cuenta administradora ni modificando contraseñas de clientes. La prueba real de entrega se hará con una cuenta de prueba cuyo correo controle el propietario.

## Límites y seguridad

El SMTP predeterminado de Supabase se limita a direcciones del equipo del proyecto y tiene límites de envío; no es adecuado para una tienda que envía recuperación a clientes. El SMTP personalizado de Gmail elimina esa restricción de destinatarios dentro del servicio de Supabase, pero Gmail sigue sujeto a los límites, las políticas antiabuso y la reputación del propio Google. Para el volumen normal de recuperación de una tienda pequeña es un punto de partida; si el volumen crece, debe reevaluarse un servicio transaccional.

La contraseña de aplicación de Google permite acceder al correo desde el cliente SMTP. Trátala como secreto: guárdala solo en el campo de contraseña SMTP de Supabase y revócala en Google cuando deje de utilizarse. Si cambia la contraseña principal de Google, Google revoca las contraseñas de aplicación y será necesario generar otra.
