# Activar "Elegir fotos con mi cuenta de Google" en el celular

Para que **Inf Gallery** pueda usar la cuenta de Gmail de tu celular con el **Selector de Google Fotos**, Google exige que la app esté registrada en un proyecto de **Google Cloud**. Es **gratis**, se hace **una sola vez** y toma unos 5 minutos. Solo tú puedes hacerlo, porque se hace con tu cuenta de Google.

> Inf Gallery solo pide permiso para **leer las fotos que tú elijas** en el selector de Google (`photospicker.mediaitems.readonly`). No puede ver el resto de tu biblioteca ni borrar nada.

## Pasos

1. Entra a **https://console.cloud.google.com/** con tu Gmail.
2. Arriba, en el selector de proyectos → **Nuevo proyecto** → nombre: `Inf Gallery` → **Crear**.
3. Menú ☰ → **APIs y servicios** → **Biblioteca** → busca **"Photos Picker API"** → **Habilitar**.
4. Menú ☰ → **APIs y servicios** → **Pantalla de consentimiento de OAuth** (o *Google Auth Platform*):
   - Tipo de usuario: **Externo** → Crear.
   - Nombre de la app: `Inf Gallery`; correo de asistencia: tu Gmail → Guardar.
   - En **Público / Usuarios de prueba** → **Agregar usuarios** → escribe **tu Gmail** (el del celular) → Guardar.
5. Menú ☰ → **APIs y servicios** → **Credenciales** → **Crear credenciales** → **ID de cliente de OAuth**:
   - Tipo de aplicación: **Android**.
   - Nombre del paquete: `com.galeriainfinite.app`
   - Huella digital del certificado SHA-1:
     ```
     DE:84:E8:C4:E6:5A:D5:DD:EC:8F:EC:07:8C:D1:E7:A3:1E:91:4D:92
     ```
   - **Crear**. (No hace falta copiar nada: Google reconoce la app por su paquete y su huella.)
6. Listo. En el celular abre Inf Gallery → **Mis fotos de Google** → **Elegir fotos con mi cuenta de Google**.

## Si algo falla

| Mensaje en la app | Qué revisar |
|---|---|
| *Falta registrar Inf Gallery en Google Cloud* | Paso 5: paquete y SHA-1 exactos. Los cambios pueden tardar unos minutos. |
| *Falta activar la "Photos Picker API"* | Paso 3. |
| *Google no dio permiso (403)* | Paso 4: tu Gmail debe estar en **Usuarios de prueba**. |
| *Este celular no tiene los servicios de Google necesarios* | El celular no tiene Google Play Services (por ejemplo, algunos Huawei). Usa el programa de la laptop: *Mis fotos de Google*. |

## Limitaciones de Google (no de Inf Gallery)

- El selector oficial permite elegir **hasta 2000 elementos por vez**.
- Google **no permite a ninguna app borrar** fotos de Google Fotos con esta API. Para liberar espacio en la nube usa el programa de la laptop (*Mis fotos de Google → Migrar*, que trabaja con tu sesión web) o bórralas tú en Google Fotos.
