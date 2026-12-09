<p align="center">
  <img src="docs/capturas/logo.png" width="128" alt="Logo de Inf Gallery">
</p>

<h1 align="center">Inf Gallery</h1>

<p align="center">
  <b>Pasa las fotos de Google Fotos a tu computadora mediante sincronización e IA, y libera espacio en la nube y en tu celular.</b><br>
  App de galería para Android + programa para Windows 11, conectados por Wi-Fi.
</p>

---

## ¿Qué hace?

| | |
|---|---|
| 📱 **Galería completa para Android** | Basada en [Aves](https://github.com/deckerst/aves), una de las mejores galerías de código abierto: línea de tiempo, álbumes, mapa, búsqueda, visor de videos y metadatos. Puede ser tu galería predeterminada. |
| ☁️ **Google Fotos → laptop** | El programa de Windows abre Google Fotos en una ventana de Chrome **donde inicias sesión tú mismo**. Luego descarga cada foto **original**, comprueba que está completa y **solo entonces la borra** de Google Fotos (papelera o borrado permanente, tú eliges). |
| 🔁 **Celular → laptop** | Mueve las fotos y videos guardados en el celular a la laptop. Cada archivo se borra del celular **solo cuando la laptop confirma que lo recibió idéntico** (misma huella SHA-256). Opción de mover automáticamente cada foto nueva. |
| 🔒 **Sigue con el celular bloqueado** | Servicio en primer plano con notificación fija: la sincronización solo se detiene cuando tú la detienes o cierras la app. |
| ⏯️ **Retoma donde quedó** | Todo el avance se guarda en un registro (`.galeria-infinite/progreso.jsonl` dentro de la carpeta destino). Si se corta la luz, se reinicia la laptop o se cierra el programa, al volver **continúa solo** la migración (salvo que tú la hayas pausado), reconoce lo que ya está en la laptop y no repite nada. |
| ⚡ **Hasta 20 descargas a la vez** | Aprovecha tu internet: 1, 5, 10 o 20 fotos simultáneas (Ajustes). Lista la biblioteca completa de Google Fotos, también con más de 10 000 fotos y videos. |
| 🏷️ **Metadatos guardados** | Fecha real, cámara, lente, GPS, tamaño, exposición, ISO y la descripción de Google se guardan en `.galeria-infinite/metadatos.jsonl` (sin tocar tus archivos) para ordenar y filtrar mejor. |
| 📲 **Google Fotos desde el celular, sin laptop** | Entra con la cuenta de Gmail de tu celular (sin escribir contraseña) y elige en el selector oficial de Google qué fotos ver: aparecen en tu galería junto a las del celular. Se guarda una copia liviana para ver; el original sigue en Google Fotos. |
| 🔑 **Tu cuenta de Chrome en el programa** | El programa detecta la cuenta de Google de tu Chrome y abre el inicio de sesión con ese correo ya puesto: solo confirmas (contraseña, PIN/huella de Windows o aviso en el celular). Se hace una sola vez. |
| ☁️ **Mis fotos de Google** | En el programa y en la app: mira tu galería de Google Fotos, las ya migradas aparecen con ✓, elige cuáles pasar a la laptop (*Migrar seleccionadas*) o *Migrar todo*. En el celular se ve a través de la laptop, donde está tu sesión de Google. |
| 🧭 **¿Dónde quieres ver tus fotos?** | Toca **Colección ▾** en el celular y marca con casillas **📱 Celular**, **💻 Laptop** y/o **☁️ Google Fotos**: si eliges varios los ves todos juntos, ordenados por fecha, con el origen de cada foto. Ideal si tu celular no tiene espacio: tus fotos de la laptop se ven igual desde la app. El menú de *Colección* quedó reducido a lo esencial. |
| ✅ **Sincronización que confirma** | "¡Sincronizado!" con check verde en ambos lados; si la laptop cambió su código, el celular lo dice claro y ofrece *Escanear de nuevo*. |
| 🖥️ **Pestaña Galería en el programa** | Junto a *Inicio*, *Google Fotos* y *Limpieza*: tus fotos como en el celular, por fechas, con filtros (fotos, videos, con ubicación, por cámara), búsqueda y visor a pantalla completa con zoom y flechas (← →). Abre videos con tu reproductor. |
| 🔄 **Fotos nuevas automáticas** | Mientras la laptop esté encendida, cada 10 minutos revisa Google Fotos y trae lo nuevo a tu carpeta. Así nunca pierdes una foto, aunque se pierda el celular. |
| 🖼️ **Ver las fotos de tu PC desde el celular** | La laptop sirve tu biblioteca por Wi-Fi: miniaturas, fotos a pantalla completa con zoom y videos. Lo que ves queda en la caché del celular para verlo aunque la laptop esté apagada. |
| 🗂️ **Tres modos** | Enviar a la papelera, borrar de forma permanente, o **solo copiar** (conservar también en Google Fotos). |
| 🔔 **Actualizaciones desde GitHub** | La app y el programa avisan al abrirse si hay una versión nueva: *Actualizar ahora*, *Recordar mañana* o *Recordar al volver a abrir*. Cada descarga se verifica con SHA-256 antes de instalarse. |
| 🪟 **Vive en la bandeja** | La X oculta el programa junto al reloj; sigue trabajando. Se cierra solo con clic derecho en su icono → *Finalizar*. Opción de iniciar con Windows. |
| ✨ **Asistente de limpieza** | En el programa (o desde el celular): revisa toda tu biblioteca de Google Fotos, reconoce lo que **ya está en la laptop** (migrado por Inf Gallery o con el mismo nombre y tamaño exacto), vuelve a verificar cada copia y lo borra de Google Fotos para liberar espacio. *Analizar* nunca borra nada. |
| 🧠 **Asistente que aprende** | Google no ofrece una forma oficial de borrar definitivamente. Inf Gallery **observa una vez** cómo lo haces tú en la papelera y después lo repite por ti, foto por foto. |

## Capturas

**Programa de Windows** — esperando al celular / ya sincronizado:

<p align="center">
  <img src="docs/capturas/windows_esperando.png" width="420" alt="Programa de Windows esperando sincronización">
  <img src="docs/capturas/windows_sincronizado.png" width="420" alt="Programa de Windows sincronizado con check verde">
</p>

**App Android:**

<p align="center">
  <img src="docs/capturas/android_menu.png" width="200" alt="Menú con Sincronizar con PC">
  <img src="docs/capturas/android_vincular.png" width="200" alt="Vincular con la laptop">
  <img src="docs/capturas/android_conectado.png" width="200" alt="Conectado a la laptop">
  <img src="docs/capturas/android_mover.png" width="200" alt="Mover fotos del celular">
</p>

## Descargas

En [Releases](https://github.com/superprinx2/Inf-Gallery/releases/latest):
- `InfGallery-Setup-1.4.0.exe` — instalador para Windows 10/11.
- `InfGallery-1.4.0-android-arm64.apk` — la mayoría de celulares. (`-armv7` para celulares antiguos.)

## Cómo usarlo

1. **En la laptop:** instala y abre *Inf Gallery* (`InfGallery-Setup-1.4.0.exe`). Verás un **código QR**.
2. **En el celular:** instala la APK, abre el menú ☰ → **Sincronizar con PC** → **Escanear código QR**.
   - ¿No funciona la cámara? Toca *"Escribe el código"* e ingresa el código `GI:…` que aparece bajo el QR.
3. La laptop mostrará un **check verde ✓ con la imagen de tu celular**.
4. En la laptop: **elige la carpeta** donde se guardarán tus fotos (¡necesitas espacio libre suficiente!).
5. Pulsa **Iniciar sesión con Google** e inicia sesión con tu Gmail en la ventanita de inicio de sesión que abre el programa (sin barras de navegador). Cuando entras, la ventana **se oculta sola** y el programa trabaja en segundo plano.
6. Pulsa **Empezar migración** (en la laptop o desde el celular). Puedes **pausar** y **continuar** cuando quieras.

> 💡 La primera vez, Windows puede preguntar si permites que el programa use la red: elige **Redes privadas → Permitir**.
> En el celular, acepta *"Ignorar optimización de batería"* para que siga funcionando bloqueado.

### Modos de borrado en Google Fotos

- **Enviar a la papelera** (recomendado): recuperable durante 60 días desde Google Fotos.
- **Borrar de forma permanente**: libera espacio al instante. Requiere enseñarle al programa una vez (Ajustes → *Aprender*). Pide confirmación porque no se puede deshacer.

En ambos modos, **ninguna foto se borra sin antes verificar** que la copia local está completa (tamaño exacto informado por Google + firma de formato válida + huella SHA-256 tras moverla a su carpeta).

## Seguridad y privacidad

- Tus fotos viajan **solo dentro de tu Wi-Fi**, directo del celular a la laptop. No hay servidores intermedios.
- El código QR contiene un **token aleatorio**: ningún otro dispositivo de la red puede enviar ni pedir nada sin él. *Desvincular* genera uno nuevo.
- **El programa nunca ve tu contraseña de Google**: inicias sesión tú en una ventana normal de Chrome con un perfil propio de Inf Gallery.
- Los nombres de archivo se limpian para que nada pueda escribirse fuera de la carpeta destino.

## Estructura del proyecto

```
packages/gi_core/   Núcleo compartido (Dart): protocolo Wi-Fi, verificación, registro de avance, motor de migración
windows_app/        Programa de Windows (Flutter): QR, estado del celular, Google Fotos vía Chrome DevTools, instalador
android_app/        App Android (fork de Aves, sabor "libre") + pantalla Sincronizar con PC + servicio en primer plano
branding/           Generador del logo
```

## Compilar

Requisitos: Flutter 3.50, Android SDK 36/37 + NDK 28, Visual Studio Build Tools (C++), y en Windows el **Modo de desarrollador** activado.

```powershell
# Núcleo + pruebas
cd packages/gi_core; dart test
# Windows (.exe + instalador)
cd windows_app; flutter test; flutter build windows --release
& "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe" installer\galeria_infinite.iss
# Android (APK)
cd android_app; flutter build apk --flavor libre -t lib/main_libre.dart --release --split-per-abi
```

## Pruebas

- **gi_core:** 97 pruebas (descargas simultáneas, retomar tras reinicio, metadatos) (incluye vigilancia de fotos nuevas, modo solo copiar, biblioteca con miniaturas y video por rangos, actualizaciones verificadas) (QR, verificación, carpetas, registro tras corte de luz, motor de migración con nube simulada: pausa/reanudar, sesión expirada, sin espacio, archivos corruptos que **nunca** se borran, 300 fotos de estrés, servidor Wi-Fi con autenticación y subidas simultáneas).
- **Windows:** 61 pruebas (interfaz botón por botón, Google Fotos con Chrome real por DevTools, actualizaciones) + prueba real del instalador: instalar, actualizar de 1.0 a 1.1 con reapertura automática y desinstalar.
- **Android:** 27 pruebas (Google Fotos con la cuenta del celular, sincronización, Fotos en mi PC con y sin conexión, vista combinada Celular + Laptop + Google Fotos) + prueba real en emulador Android 14 (emparejar, mover fotos, borrado verificado y funcionamiento con la pantalla bloqueada).

## Proyectos en los que se basa

- [Aves](https://github.com/deckerst/aves) — galería Android (BSD-3-Clause). Inf Gallery es un fork con marca y funciones nuevas.
- [Google-Photos-Toolkit](https://github.com/xob0t/Google-Photos-Toolkit) — documentación práctica de las llamadas internas de la web de Google Fotos.
- Ideas de [LocalSend](https://github.com/localsend/localsend) y [Syncthing](https://github.com/syncthing/syncthing) para el emparejamiento local, y de [gphotos-sync](https://github.com/gilesknap/gphotos-sync) / [GooglePhotosTakeoutHelper](https://github.com/TheLastGimbus/GooglePhotosTakeoutHelper) (fechas desde el nombre del archivo, organización por año/mes).

**Mejoras respecto a esos proyectos:** Google cerró en 2025 el acceso de la API oficial a la biblioteca completa, por eso `gphotos-sync` y `rclone` dejaron de servir para esto. Inf Gallery trabaja con tu propia sesión web, descarga los **originales**, **verifica antes de borrar**, **retoma** tras interrupciones y une todo con el celular en una sola experiencia visual.

## Aviso

Proyecto independiente, no afiliado a Google. La automatización usa la web de Google Fotos y puede dejar de funcionar si Google la cambia. Úsalo solo con tu propia cuenta y conserva copias de seguridad de lo importante.

## Licencia

- Código nuevo de Inf Gallery: MIT (ver `LICENSE`).
- `android_app/` deriva de Aves y conserva su licencia **BSD-3-Clause** (ver `android_app/LICENSE`).
