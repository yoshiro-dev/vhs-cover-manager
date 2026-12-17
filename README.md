<p align="center">
  <img src="assets/logo.svg" alt="VHS COVER MANAGER" width="480">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/versi%C3%B3n-2.2-f59e0b" alt="Versión 2.2">
  <img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078d4" alt="Windows 10 y 11">
  <img src="https://img.shields.io/badge/PowerShell-5.1-5391fe" alt="PowerShell 5.1">
  <img src="https://img.shields.io/badge/FFmpeg-requerido-007808" alt="FFmpeg requerido">
</p>

Inserta portadas PNG en videos MP4 y edita sus metadatos, todo desde una interfaz gráfica o desde la consola. Usa FFmpeg con `-c copy`, así que **no recodifica audio ni video** y no pierde calidad. Los archivos originales nunca se modifican.

Nació para organizar videos de VHS digitalizados, pero sirve para cualquier colección de MP4.

## Características

- Portadas PNG incrustadas en MP4, de forma individual o por lotes.
- Edición de **19 campos de metadatos** desde la interfaz gráfica.
- Asistente para completar metadatos con ChatGPT: copias el prompt, pegas el JSON de respuesta y lo revisas antes de guardar.
- Lista de videos con selección múltiple y arrastrar y soltar.
- Barra de progreso y botón Cancelar; la ventana no se congela mientras FFmpeg trabaja.
- Tema Automático (según Windows), Claro u Oscuro, con tamaño de texto ajustable.
- Configuración guardable, con valores predeterminados propios y de fábrica.
- Accesible: contraste AA en ambos temas, foco visible, navegación completa por teclado y nombres para lectores de pantalla.
- Modo consola con todas las funciones.

## Requisitos

- Windows 10 u 11 con Windows PowerShell 5.1.
- [FFmpeg](https://ffmpeg.org/download.html) y FFprobe en el `PATH`, o configura sus rutas desde la app (*Configuración → Rutas → Detectar automáticamente*).

## Instalación

1. Descarga el repositorio (*Code → Download ZIP*) o clónalo:

   ```powershell
   git clone https://github.com/yoshiro-dev/vhs-cover-manager.git
   ```

2. Instala FFmpeg si todavía no lo tienes.
3. Ejecuta `INICIAR_INTERFAZ_GRAFICA.bat`.

## Uso

| Archivo | Qué hace |
| --- | --- |
| `INICIAR_INTERFAZ_GRAFICA.bat` | Abre directo la interfaz gráfica. |
| `INICIAR_VHS_COVER_MANAGER.bat` | Abre según el ajuste *Al iniciar abrir* (consola por defecto). |

Desde el `.bat` principal también puedes forzar el modo: `INICIAR_VHS_COVER_MANAGER.bat -Gui` o `-Consola`.

### Procesar (`Ctrl+1`)

Agrega videos con *Agregar* o arrastrándolos a la lista, elige la portada, revisa la vista previa y procesa. El registro muestra cada paso con su hora.

### Metadatos (`Ctrl+2`)

1. Elige un video (*Examinar* o *Usar de la lista*) y pulsa *Cargar metadatos*.
2. Edita los campos: título, descripción, comentario, fecha, año, género, artista, álbum, artista del álbum, compositor, editorial, copyright, pista, disco, sinopsis, serie, temporada, episodio y palabras clave.
3. Pulsa *Guardar en una copia*. Se crea un archivo nuevo con sufijo `_META` en la carpeta de salida y solo se aplican los campos que cambiaste. Un campo vaciado borra ese metadato.

*Restaurar valores cargados* deshace tus ediciones. También verás los datos técnicos del video: contenedor, duración, tamaño, bitrate, streams y si ya tiene portada adjunta.

### Configuración (`Ctrl+3`)

- **Rutas:** videos, portadas, salida, FFmpeg y FFprobe, con estado de cada ruta (Correcto, Aviso o Error).
- **Salida:** sufijo, sobrescribir, abrir carpeta al terminar y confirmar antes de procesar.
- **Apariencia:** tema y tamaño de texto (9 a 14). Respeta el alto contraste de Windows.
- **Inicio y guardado:** recordar la configuración, guardar o cargar tus predeterminados, cargar los de fábrica, y elegir si abre en consola o interfaz gráfica.

### Atajos de teclado

| Atajo | Acción |
| --- | --- |
| `Ctrl+1` / `2` / `3` / `4` | Cambia de pantalla |
| `Ctrl+S` | Aplica la configuración |
| `Supr` | Quita videos de la lista |
| `Alt` + letra subrayada | Activa botones y campos |

## Seguridad de tus archivos

- Los originales no se modifican; todo se escribe en la carpeta de salida.
- Si el nombre de salida ya existe, se crea uno numerado (`_PORTADA_1`) en lugar de sobrescribir.
- Nunca se escribe sobre el original, aunque el sufijo esté vacío y la salida sea la misma carpeta.
- Si cancelas o falla un proceso, se borra el archivo parcial.

## Configuración guardada

Se guarda en `VHS_CONFIG.json`, junto al script. Si esa carpeta no permite escribir, se usa `%APPDATA%\VHS_COVER_MANAGER`. Lee automáticamente el formato de la versión 2.1.

## Modo consola

Conserva todo: administrar videos y portadas, portada individual y por lotes, comprobar FFmpeg y FFprobe, herramientas de metadatos, configuración y una opción para abrir la interfaz gráfica.

## Licencia

Pendiente de definir.
