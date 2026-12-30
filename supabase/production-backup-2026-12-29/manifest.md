# Respaldo de código desplegado en Supabase producción — 29-12-2026

Proyecto: `kfllglkfncebpknnugnx` (Tienda-El-Castillo), PostgreSQL 17.11, región `us-east-2`.
Web snapshot base: `38ac17254e3510b3c7e83468715b6ba5d1d33500`.
Rama de respaldo web: `backup/pre-visual-refresh-2026-12-29`.

## Edge Functions capturadas desde el proyecto productivo

| Función | Versión | verify_jwt | SHA-256 informado por Supabase |
|---|---:|---|---|
| central-one-player-validate | 9 | true | 0ab098aeb76b4bb38aa07779d4a01bacef4add9c68378ac8388040e7c383e225 |
| central-one-sync | 11 | false | 9f9f654074135c82e723b74643604b33da55cd803a972e7117a9b4e021b541a8 |
| central-one-order | 34 | false | b785da931c1a8b8a20b0236d1c426a5bf338a66603162a61103acbea784f7d04 |
| ete-cubacel-api | 6 | false | 66b1c7d83e6268ded86d9d919705595210d124c63fc877be2c5ea57bfb5b9019 |
| central-one-read | 7 | true | 1a59de600d6d78319d9c3505766b65641e30f3e46a54a2ae54a5988cf89dbb39 |

Se guardaron los archivos fuente retornados por Supabase, incluidas las dependencias `_shared/central-one-endpoint.ts` cuando formaban parte del paquete desplegado. Los archivos se almacenan bajo `supabase/production-backup-2026-12-29/edge-functions/`.

## Límites

- Este directorio conserva el código desplegado de las cinco Edge Functions y sus archivos compartidos retornados por Supabase.
- No incluye valores de secretos del entorno, Vault, service_role, contraseñas, credenciales externas, datos de Auth, datos de clientes, filas de negocio ni binarios de Storage.
- No es un dump PostgreSQL restaurable ni una copia completa de la instancia.
- La fotografía técnica de esquema, políticas, índices, triggers, migraciones y configuración se documenta por separado en la memoria Obsidian/GitHub.
- La exportación completa de datos PostgreSQL y de los bytes del bucket Storage requiere un procedimiento de exportación separado y verificado.

Creado en rama aislada; no se modificó `main` ni se desplegó ninguna función.
