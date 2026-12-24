# ffsamel

Dylib de registro de impacto forzado para el cliente iOS del servidor privado
Project Samel (bundle `com.projectsamel.ios`).

## Compilar
Push a `main` o lanza el workflow `build-dylib` a mano. El artefacto `ffsamel`
sale con el `.dylib` y el `.deb`.

## Instalar
- **Sin jailbreak**: abre el `.dylib` con TrollFools y lo inyectas en FreeFire.
- **Con jailbreak**: instala el `.deb` con Sileo/Filza y reinicia el juego.

## Ajustar
`Tweak.x` -> `kHitNames` (más nombres = más cobertura) y `hook_radius`
(el `3.0f` es el multiplicador de hitbox).
