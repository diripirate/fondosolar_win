# FondoSolar para Windows 11

FondoSolar mezcla una imagen de día y otra de noche según la posición del Sol. La imagen de día aparece durante la hora anterior a la salida del sol. La de noche aparece durante la hora anterior a la puesta. La mezcla se actualiza cada 60 segundos de forma predeterminada.

## Abrir la interfaz

1. Extrae o clona todos los archivos del repositorio en una carpeta.
2. Haz doble clic en **Abrir FondoSolar.cmd**.
3. Las imágenes por defecto (`images\dia.jpg` y `images\noche.jpg`) ya vienen cargadas automáticamente; si quieres usar otras, cámbialas con **Buscar…**.
4. Elige la fuente de ubicación y ajusta el intervalo y la duración.
5. Pulsa **Activar / aplicar**.

Conserva juntos los archivos del paquete para volver a abrir la interfaz, o ábrela directamente desde el icono de la bandeja del sistema. Puedes cerrar la ventana después de activar el fondo. La tarea programada sigue funcionando y se inicia al entrar en tu sesión de Windows.

## Icono en la bandeja del sistema (junto al reloj)

Mientras FondoSolar está en ejecución, muestra un icono junto al reloj de Windows 11 (sol/noche cuando está activo; gris con símbolo de pausa `||` cuando está pausado).

Haz clic izquierdo o derecho sobre el icono para:

- Ver el estado actual, el porcentaje de luz del día y la hora de la próxima salida o puesta del sol.
- **Pausar / Reanudar**: detiene temporalmente los cambios de fondo sin cerrar el icono, para poder reanudar con un clic.
- **Actualizar fondo ahora**: fuerza una comprobación y aplicación inmediata.
- **Abrir configuración…**: abre la ventana de ajustes.
- **Salir**: detiene el proceso en segundo plano y retira el icono hasta el próximo inicio de sesión o hasta volver a activarlo.

> En Windows 11, los iconos nuevos pueden aparecer inicialmente dentro de la flecha `^` (*Mostrar iconos ocultos*). Puedes arrastrar el icono de FondoSolar directamente junto al reloj o activarlo en **Configuración → Personalización → Barra de tareas → Otros iconos de la bandeja del sistema**.

## Rendimiento y seguridad en Windows 11

- **Sin impacto en `explorer.exe` ni en el sistema**: solo usa la API documentada de Windows (`SystemParametersInfo` con `SPI_SETDESKWALLPAPER`). No inyecta código, no instala controladores ni servicios, no reinicia `explorer.exe` y se ejecuta con permisos estándar de tu usuario (`Limited`), sin privilegios de administrador.
- **Segundo plano real sin ventanas abiertas**: se lanza de forma totalmente invisible mediante `conhost.exe --headless` (el host nativo de Windows 11), evitando que se quede abierta ninguna ventana de CMD, PowerShell ni Terminal de Windows mientras el icono permanece en la bandeja del sistema.
- **Consumo mínimo**: trabaja con prioridad `BelowNormal`, bucle orientado a eventos (`0 %` de CPU en reposo), caché de configuración y eventos solares, imágenes normalizadas al mismo tamaño al instalar para mezclarlas en milisegundos y liberación automática de memoria inactiva. Al detenerse, retira el icono de forma ordenada para evitar iconos fantasma.

## Opciones

- **Ubicación de Windows** consulta la ubicación del dispositivo. Puede fallar si Windows no permite el acceso desde PowerShell.
- **IP aproximada** consulta a ipwho.is por HTTPS cada 30 minutos. El servicio recibe la IP pública de tu conexión. Una VPN o una red móvil pueden reducir la precisión.
- **Coordenadas fijas** usa la latitud y longitud que introduzcas. El sur y el oeste llevan signo negativo.
- **Intervalo** define cuántos segundos pasan entre actualizaciones. Admite de 15 a 3600 segundos. Un intervalo menor produce pasos más pequeños durante la mezcla.
- **Duración** define los minutos anteriores a cada salida y puesta del sol que dura la mezcla. Admite de 1 a 180 minutos.
- **Vista previa** genera una imagen sin cambiar el escritorio. Marca **Simular hora** para elegir una fecha y hora del equipo.

Si una consulta automática falla después de la instalación, se conserva la última ubicación válida y se vuelve a intentar después de cinco minutos.

## Desactivar o desinstalar

**Desactivar** detiene el proceso y deshabilita su tarea de inicio. Conserva los ajustes para que puedas volver a pulsar **Activar / aplicar**. Se intenta recuperar el fondo anterior guardado.

**Desinstalar** elimina la tarea y los archivos creados por FondoSolar en su carpeta de instalación. Se conserva cualquier archivo ajeno al programa. Si el archivo original del fondo sigue disponible, se restaura. Si no está disponible, se solicita el fondo predeterminado de Windows. Tus imágenes de origen permanecen intactas.

La carpeta de instalación es `%LOCALAPPDATA%\FondoSolar`. Los errores del proceso se guardan en `errores.log` dentro de esa carpeta.

## Imágenes y compatibilidad

Usa imágenes JPG o PNG con el mismo encuadre y resolución para que sus elementos coincidan. Si las proporciones difieren, la imagen nocturna se recorta al centro para cubrir el tamaño de la diurna. Windows decide cómo encajar el fondo en las pantallas.

Si otra función cambia el fondo, selecciona **Imagen** en Configuración → Personalización → Fondo. La tarea se crea para el usuario actual y normalmente no requiere permisos de administrador. Si la organización impide crear tareas o ejecutar scripts, consulta con su administrador.

## Uso desde PowerShell

La interfaz utiliza Windows PowerShell 5.1. También puedes usar el motor directamente desde la carpeta del paquete.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\FondoSolar.ps1 -Install -UseIpLocation
```

Si omites `-DayImage` y `-NightImage`, se usan automáticamente `images\dia.jpg` e `images\noche.jpg` junto al script. También puedes indicar rutas personalizadas (relativas o absolutas) con `-DayImage "images\dia.jpg" -NightImage "images\noche.jpg"`.

Sin `-UseIpLocation`, el instalador consulta Windows. Para fijar la ubicación, usa `-Latitude 40.4168 -Longitude -3.7038`. Puedes añadir `-IntervalSeconds 15 -TransitionMinutes 60`.

Los modos `-Enable`, `-Disable`, `-Uninstall` y `-Status` administran la instalación existente. El modo `-Preview` permite generar una imagen sin cambiar el fondo. Consulta los parámetros con `Get-Help .\FondoSolar.ps1`.

## Referencias

- [Ecuaciones solares de NOAA](https://www.gml.noaa.gov/grad/solcalc/solareqns.PDF)
- [Ubicación de Windows](https://learn.microsoft.com/en-us/uwp/api/windows.devices.geolocation.geolocator.getgeopositionasync)
- [Consulta por IP de ipwho.is](https://ipwhois.io/documentation)
- [SystemParametersInfo de Windows](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-systemparametersinfow)
