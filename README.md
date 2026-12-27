# FondoSolar para Windows 11

Fondo solar dinámico para Windows 11 que mezcla suavemente una imagen de día y otra de noche según la posición real del Sol (ecuaciones solares de la NOAA). Incluye un icono en la bandeja del sistema junto al reloj para pausar o reanudar al instante y funciona completamente en segundo plano sin dejar ventanas de consola abiertas.

## Inicio rápido

1. Clona o descarga este repositorio en una carpeta local.
2. Haz doble clic en **`Abrir FondoSolar.cmd`**.
3. Por defecto ya vienen preseleccionadas las rutas relativas **`images\dia.jpg`** e **`images\noche.jpg`** (puedes cambiarlas con **Buscar…** si prefieres tus propios fondos).
4. Elige la fuente de ubicación (Windows, IP aproximada o coordenadas fijas) y ajusta el intervalo y la duración de la transición.
5. Pulsa **Activar / aplicar**.

Puedes cerrar la ventana de configuración después de activar el fondo: la tarea programada se ejecutará automáticamente al iniciar sesión en Windows.

## Icono en la bandeja del sistema (junto al reloj)

Mientras FondoSolar está en ejecución, muestra un icono junto al reloj de Windows 11:
- **Sol / noche**: activo y actualizando según la hora solar.
- **Gris con símbolo de pausa (`||`)**: pausado (0 % de CPU, sin cambiar el fondo).

Haz clic izquierdo o derecho sobre el icono para:
- Consultar el estado actual, el porcentaje de luz del día y la hora de la próxima salida o puesta del sol.
- **Pausar / Reanudar** al instante sin perder el icono.
- **Actualizar fondo ahora**.
- **Abrir configuración…**.
- **Salir** (detiene el proceso y retira el icono hasta el próximo inicio de sesión o reactivación).

> En Windows 11, los iconos nuevos pueden aparecer inicialmente dentro de la flecha `^` (*Mostrar iconos ocultos*). Arrástralo directamente junto al reloj o actívalo en **Configuración → Personalización → Barra de tareas → Otros iconos de la bandeja del sistema**.

## Rendimiento y seguridad en Windows 11

- **Sin impacto en `explorer.exe` ni en el sistema**: solo usa la API documentada `SystemParametersInfoW` (`SPI_SETDESKWALLPAPER`). No inyecta código, no instala servicios ni controladores, no reinicia `explorer.exe` y corre con permisos estándar de usuario (`Limited`).
- **Segundo plano real sin ventanas CMD/Terminal**: se lanza mediante el binario nativo `conhost.exe --headless`, evitando que Windows Terminal o CMD dejen una ventana abierta.
- **Consumo mínimo**: prioridad `BelowNormal`, bucle orientado a eventos (`0 %` de CPU en reposo), caché de configuración y eventos solares, mezcla rápida 24 bpp en memoria y liberación automática de RAM inactiva (~2 MB en reposo).

## Uso desde PowerShell

```powershell
# Instalar usando los fondos por defecto (images\dia.jpg e images\noche.jpg)
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\FondoSolar.ps1 -Install -UseIpLocation

# Instalar con coordenadas fijas e imágenes personalizadas
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\FondoSolar.ps1 -Install -DayImage "images\dia.jpg" -NightImage "images\noche.jpg" -Latitude 40.4168 -Longitude -3.7038
```

Consulta más detalles en [LEEME.md](LEEME.md).
