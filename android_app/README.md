# Galería Infinite — app Android

Fork de [Aves](https://github.com/deckerst/aves) (BSD-3-Clause, © 2020 Thibault Deckers) con:

- Marca e íconos de Galería Infinite.
- Pantalla **Sincronizar con PC** (`lib/sync/`): escáner QR, código manual, estado de la laptop,
  control remoto de la migración de Google Fotos y envío verificado de fotos del celular.
- Servicio en primer plano `SyncForegroundService.kt` (sigue funcionando con el celular bloqueado).
- Borrado por lotes con `MediaStore.createDeleteRequest` tras la confirmación de la laptop.

Compilar: `flutter build apk --flavor libre -t lib/main_libre.dart --release --split-per-abi`
