# Respaldo del PC para el APK base de YouTube

## Por qué existe
Para parchear YouTube hace falta el APK original, y se baja de APKMirror. Desde el
2026-12-03 APKMirror le da 403 a los servidores de GitHub y el build diario se quedó
sin poder construir. Ahora hay dos caminos, los dos automáticos:

1. **GitHub directo** (el de siempre). Si APKMirror lo deja pasar, todo sigue como antes.
2. **El PC de casa** (HP Pavilion x360). Si APKMirror da 403, el build le pide el APK al PC.

## Cómo funciona
- **Almacén:** cada APK base que se logra bajar queda guardado como artifact
  `base-apk-<paquete>-<versión>` (90 días). El build diario busca ahí primero, así que se
  baja UNA vez por versión y no una por día.
- Si no está en el almacén y APKMirror da 403, el build lanza `seed-apks-pc.yml` con las
  versiones que necesita.
- Ese workflow corre en el runner del PC (etiqueta `apk-pc`): baja los APKs con la IP de
  casa, los sube al almacén y relanza el build (`via_pc=true`, para evitar bucles).
- El PC tiene que estar prendido y con internet. Si está apagado o dormido, el pedido
  espera en cola hasta 24 h y arranca cuando vuelva.

## Instalar el runner (una sola vez, en el PC)
1. Repo > Settings > Actions > Runners > New self-hosted runner: copiar el token que
   aparece (dura 1 hora), o pedírselo a Claude.
2. PowerShell **como administrador**:
   ```
   $env:RUNNER_TOKEN = "TOKEN"
   iex (iwr -UseBasicParsing https://raw.githubusercontent.com/alexyoj123-tech/yt-personal/main/project-a/scripts/install-runner-windows.ps1).Content
   ```
3. Comprobar: Settings > Actions > Runners debe mostrar `hp-pavilion-x360` en verde (Idle).

## Si algo falla
- `debug/last-error.log`: qué pasó en GitHub. `debug/seed-error.log`: qué pasó en el PC.
- Cola de pedidos: pestaña Actions > "respaldo · APK base desde el PC".
- Desinstalar el runner (PowerShell admin): `cd C:\actions-runner; .\config.cmd remove --token <token de remoción>`.

## Seguridad
Un runner en un repo público solo es seguro si ningún desconocido puede hacerle ejecutar
código. El repo exige tu aprobación para los workflows de PRs de externos (Settings >
Actions > General). **Nunca apruebes** una ejecución de alguien que no conozcas. El runner
corre como servicio sin permisos de administrador (NETWORK SERVICE), no con tu usuario.
