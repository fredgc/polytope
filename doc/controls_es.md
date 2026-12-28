# Controles

La barra superior contiene varios controles:

1.  **Configuración** (icono de engranaje): Configura colores, grosor de
    aristas/vértices, recorte de líneas, tema y botones en pantalla.

2.  **Tipo de politopo**: Selecciona el politopo regular a mostrar (Símplex,
    Cubo, Ortoplejo, Dodecaedro, Icosaedro, 24-celdas, 120-celdas o
    600-celdas).

3.  **Dimensión**: Elige la dimensión (de 2 a 5).

4.  **Corte (Slice)**: Activa o desactiva la sección transversal del
    hiperplano.

5.  **Menú de movimiento / transformación**: Selecciona el modo de arrastre y
    botones (`Rotate R3`, `Rotate R4`, `Rotate R5`, `Zolly`, `Translate` o
    `Scale`) o alinea la vista (vértice, arista, cara o 3-celda al frente).

6.  **Ayuda** (`?`) e **Idioma** (icono de globo): Abre la documentación o
    cambia el idioma.

## Web y Escritorio (Ratón y Teclado)

-   **Arrastrar**: Rota, ajusta la perspectiva (`Zolly`), traslada o escala
    según el modo activo.

-   **Rueda del ratón**: Acerca o aleja el zoom.

-   **Deslizar rápido (Fling)**: Aplica velocidad en `Rotate R3` o en el
    deslizador de corte para mantener el movimiento continuo.

-   **Clic / Toque**: Detiene el giro en el lienzo, o salta y detiene el
    deslizador de corte.

-   **Teclas de flecha**: Aplican la herramienta de movimiento actual.

-   **`]` / `[`** (o **Re Pág / Av Pág**, **Teclado numérico `+` / `-`**):
    Acercar o alejar.

-   **Teclas modificadoras**: Mantén **Shift** (`Rotate R4`), **Shift+Ctrl**
    (`Rotate R5`), **Ctrl** (`Zolly`), **Alt** (`Translate`) o **Ctrl+Alt**
    (`Scale`).

-   **`0`, `1`, `2`, `3`**: Alinea vértice, arista, cara o 3-celda al frente.

-   **Espacio**: Pausa la rotación y la animación del corte cuando el lienzo
    tiene el foco.

-   **`+` / `-`** (o `=`): Acelera o ralentiza la animación del corte.

## Móvil (Táctil)

-   **Arrastrar, deslizar y tocar**: Rota, desplaza, aplica giro o toca para
    detener la rotación.

-   **Pellizcar y girar**: Pellizcar con dos dedos escala el politopo; girar
    con dos dedos rota en el plano de la pantalla.

-   **Botones de acceso rápido en pantalla (`S`, `C`, `A`)**: Activados por
    defecto en teléfonos y tabletas (ajustable en Configuración) como
    equivalente táctil de Shift, Ctrl y Alt.

-   **Botones de paneo/zoom en pantalla**: Opcionales en Configuración. Un
    doble toque en una flecha en `Rotate R3` aumenta el giro; el botón central
    Detener frena el giro.

## Android TV (Control remoto D-Pad)

*Esta sección aplica solo a versiones de Android TV.*

-   **Navegación**: Usa las flechas del D-Pad y **Seleccionar** para moverte
    por la barra superior, los botones de rotación/zoom y el deslizador de
    corte. Pulsar **Abajo** desde la barra superior o **Arriba** desde el
    deslizador lleva el foco al botón central de rotación.

-   **Modo de rotación activa**:

    -   **Mantén pulsado Seleccionar** en el botón central **Detener** para
        entrar en el **Modo de rotación activa** (el botón central cambia a un
        icono de globo resaltado).

    -   **Tocar una flecha**: Aumenta la velocidad de rotación en esa
        dirección.

    -   **Mantener pulsada una flecha**: Rota de forma continua mientras la
        tecla permanezca presionada.

    -   **Tocar Seleccionar**: Detiene la rotación sin salir del Modo de
        rotación activa.

    -   **Mantener pulsado Seleccionar** o pulsar **Atrás**: Sale del Modo de
        rotación activa.

-   **Deslizador de corte**: Enfoca el deslizador y pulsa **Seleccionar** para
    iniciar o detener la animación hacia adelante, o usa **Izquierda /
    Derecha** para avanzar manualmente.

-   **Configuración**: Usa **Arriba / Abajo** para pasar de un ajuste a otro.
    En los deslizadores, pulsa **Seleccionar** para editar, **Izquierda /
    Derecha** para cambiar el valor y **Seleccionar** o **Atrás** para salir.

## XR (WebXR y Android XR)

-   **Entrar y salir**: Los visores OpenXR abren una pantalla 2D inicial con
    **Enter XR**, **2D App View**, Configuración, Ayuda e Idioma. En WebXR,
    pulsa el botón XR para entrar en AR (passthrough) o VR (opaco). Pulsa
    **Exit XR** en el panel flotante para salir.

-   **Apuntar y pellizcar**: Apunta con el rayo de cualquier mano a un botón
    del panel flotante y pellizca para hacer clic.

-   **Pellizco y arrastre con una mano**: Aplica el modo activo del menú
    **Mode** (`R3`, `R4`, `R5`, `Zolly`, `Move` o `Scale`).

-   **Impulsar y detener**: Arrastrar rápido en un modo de rotación inicia giro
    continuo; volver a pellizcar el politopo lo detiene.

-   **Pellizco con dos manos**: Pellizca con ambas manos para escalar y mover
    el politopo en el espacio 3D.

-   **Panel de menú flotante**:

    -   **Pestaña superior**: Pellizca y arrastra la barra superior para mover
        el panel. Gira automáticamente para mirarte.

    -   **Fila 1**: **Mode** (`R3`, `R4`, `R5`, `Zolly`, `Move`, `Scale`),
        **Dim** (`2D`–`5D`), **Polytope** (los 8 politopos regulares; cambiar
        desactiva el corte), **Orient** (`Vertex`, `Edge`, `Face`, `3-Cell`,
        `Stop Spin`, `Reset`) y **Exit XR**.

    -   **Fila 2**: Casilla **Slice** para activar el corte 3D, botones **−** y
        **+** para cambiar la velocidad de animación (pausa o `1×`–`3×`) y un
        amplio **deslizador de corte**.
