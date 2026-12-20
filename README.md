# Apex IPA Cheat — dylib ESP

Dylib interno para Apex Legends Mobile iOS (`com.ea.ios.apexlegendsmobilefps`, UE4 arm64).
Inyectado en `AClient` muestra un menú ImGui con pestaña **Visuals** y ESP de cajas.

## Estructura

- `src/ue4.mm` — offsets, FNamePool, GUObjectArray, resolución de offsets por reflection, W2S
- `src/overlay.mm` — ventana overlay + ImGui + Metal + menú + ESP
- `src/main.mm` — entry point (constructor)
- `vendor/imgui` — Dear ImGui 1.91.2 + backend Metal
- `build.sh` — compila con clang de Xcode (iPhoneOS SDK)

## Compilar

GitHub Actions: `Actions → Build ApexCheat.dylib → Run workflow` y descarga el artifact.

Manual (macOS con Xcode):
```bash
bash build.sh
```

## Inyección

Requiere dispositivo jailbroken o sideload con tweaks (ElleKit/Substitute, `insert_dylib`, ESign+inject, etc.).
El dylib se carga solo al abrir el juego y crea un `UIWindow` overlay transparente.

## Notas técnicas

- `GUObjectArray` y `FNamePool` se localizaron por pattern scan en `AClient` v1.3.672.547.
- Los offsets de campos (UWorld, PlayerController, etc.) se resuelven en runtime vía reflection (ChildProperties/FProperty); los valores del SDK 1.2.886 quedan como fallback.
- Posición del jugador: `RootComponent->RelativeLocation` (válido porque el root va sin attach parent).
- Cámara: `PlayerCameraManager->CameraCachePrivate->POV`.
