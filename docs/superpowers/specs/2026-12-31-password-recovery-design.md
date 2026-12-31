# Recuperación de contraseña independiente — diseño

## Objetivo
Permitir que una persona que olvidó la contraseña solicite desde una pantalla propia de la tienda un enlace al correo que ya está asociado a su cuenta, y que desde ese enlace establezca una contraseña nueva.

## Enfoque elegido
Mantener el flujo dentro de la SPA actual y reutilizar Supabase Auth. Separar visual y funcionalmente tres estados: inicio de sesión/registro, solicitud de recuperación y establecimiento de la contraseña. No crear otro sistema de cuentas ni otra página de autenticación duplicada.

## Alcance funcional
- El acceso «¿Olvidaste tu contraseña?» abre una vista propia con un campo independiente para el Gmail de la cuenta.
- La solicitud usa auth.resetPasswordForEmail con retorno al origen/ruta canónica de la tienda.
- La respuesta al usuario es neutral, tanto si el correo existe como si no, para evitar enumeración de cuentas.
- El evento PASSWORD_RECOVERY abre la vista de contraseña nueva.
- La nueva contraseña requiere al menos 8 caracteres y coincidencia con su confirmación.
- El guardado utiliza auth.updateUser({ password }) en la sesión segura que abrió el enlace.
- Se ofrecen estados accesibles de carga, éxito y error y una forma clara de volver al acceso.
- Se conserva el registro silencioso: no se activa la confirmación de Gmail al registrarse y no se altera la protección anti-bots.

## Correo
Los mensajes de Auth deben salir mediante SMTP personalizado de Gmail con el nombre del remitente «Tienda El Castillo» y una plantilla de recuperación en español. No se guardan correo del propietario, contraseña de aplicación, token de gestión ni secretos en el repositorio. La contraseña de aplicación se configura únicamente en Authentication > SMTP Settings de Supabase producción, fuera del cliente web.

## Seguridad y restricciones
- No revelar si un correo está registrado.
- No crear endpoints públicos propios para cambiar contraseñas.
- No exponer service_role, contraseñas, App Passwords ni tokens.
- No modificar perfiles, pedidos, wallet, pagos ni tablas.
- No cambiar la política de confirmación de registro.
- El redirect de recuperación debe estar permitido en Supabase Auth URL Configuration.
- Mantener la pantalla de mantenimiento como está; esta mejora no la desactiva.

## Verificación
Pruebas automatizadas de estructura y comportamiento de la solicitud, neutralidad, recepción del evento de recuperación, validación y actualización de contraseña; sintaxis de todos los scripts inline; CI de la tienda. Una prueba real de entrega SMTP y apertura del enlace requiere configurar las credenciales Gmail en el Dashboard y usar un correo de prueba controlado.

## Criterio de terminado
La experiencia queda desplegada en la web y la configuración SMTP/redirect está comprobada en Supabase. Si falta el acceso del propietario al Gmail o al Dashboard, se deja ese paso documentado como bloqueo externo y no se afirma que el envío ya funciona.
