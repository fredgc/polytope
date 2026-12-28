# Steuerung

Die obere Leiste enthält mehrere Steuerelemente:

1.  **Einstellungen** (Zahnradsymbol): Farben, Kanten-/Punktgrößen,
    Linienclipping, Design-Helligkeit und Bildschirmtasten konfigurieren.

2.  **Polytop-Typ**: Wählen Sie das anzuzeigende reguläre Polytop (Simplex,
    Würfel, Kreuzpolytop, Dodekaeder, Ikosaeder, 24-Zeller, 120-Zeller oder
    600-Zeller).

3.  **Dimension**: Wählen Sie die Dimension (2 bis 5).

4.  **Schnitt-Schalter**: Schaltet den Hyperebenen-Querschnitt ein oder aus.

5.  **Bewegungs- / Transformationsmenü**: Wählen Sie die Aktion für Ziehen und
    Tasten (`Rotate R3`, `Rotate R4`, `Rotate R5`, `Zolly`, `Translate` oder
    `Scale`) oder richten Sie die Ansicht aus (Ecke, Kante, Fläche oder
    3-Zelle zuerst).

6.  **Hilfe** (`?`) und **Sprache** (Globussymbol): Öffnet die Dokumentation
    oder wechselt die Sprache.

## Web & Desktop (Maus & Tastatur)

-   **Ziehen**: Dreht, ändert die Perspektive (`Zolly`), verschiebt oder
    skaliert je nach aktuellem Modus.

-   **Mausrad**: Vergrößert oder verkleinert die Ansicht.

-   **Schwung (Fling)**: Verleiht Geschwindigkeit in `Rotate R3` oder auf dem
    Schnitt-Schieberegler für flüssige Bewegung.

-   **Klick / Tippen**: Stoppt die Drehung auf der Zeichenfläche oder springt
    und stoppt den Schnitt-Schieberegler.

-   **Pfeiltasten**: Führen das aktuelle Bewegungswerkzeug aus.

-   **`]` / `[`** (oder **Bild auf / Bild ab**, **Ziffernblock `+` / `-`**):
    Hinein- oder herauszoomen.

-   **Modifikatortasten**: Halten Sie **Umschalt** (`Rotate R4`),
    **Umschalt+Strg** (`Rotate R5`), **Strg** (`Zolly`), **Alt** (`Translate`)
    oder **Strg+Alt** (`Scale`).

-   **`0`, `1`, `2`, `3`**: Richtet Ecke, Kante, Fläche oder 3-Zelle nach vorn
    aus.

-   **Leertaste**: Pausiert Drehung und Schnittanimation, wenn die
    Zeichenfläche fokussiert ist.

-   **`+` / `-`** (oder `=`): Beschleunigt oder verlangsamt die
    Schnittanimation.

## Mobilgeräte (Touch)

-   **Ziehen, Wischen & Tippen**: Drehen, verschieben, Schwung geben oder zum
    Stoppen tippen.

-   **Aufziehen & Drehen**: Mit zwei Fingern skalieren oder in der
    Bildschirmebene drehen.

-   **Bildschirm-Modifikatortasten (`S`, `C`, `A`)**: Auf Smartphones und
    Tablets standardmäßig aktiv (in den Einstellungen umschaltbar) als
    Touch-Entsprechung zu Umschalt, Strg und Alt.

-   **Bildschirm-Schwenk-/Zoomtasten**: Optional in den Einstellungen. Ein
    Doppeltipp auf einen Pfeil in `Rotate R3` erhöht die Drehgeschwindigkeit;
    die mittlere Stopp-Taste hält die Drehung an.

## Android TV (D-Pad-Fernbedienung)

*Dieser Abschnitt gilt nur für Android-TV-Versionen.*

-   **Navigation**: Verwenden Sie D-Pad-Pfeile und **Auswählen**, um obere
    Leiste, Drehtasten und Schnitt-Schieberegler zu bedienen. **Nach unten**
    aus der oberen Leiste oder **Nach oben** vom Schnitt-Schieberegler springt
    zur mittleren Drehtaste.

-   **Aktiver Rotationsmodus**:

    -   **Auswählen gedrückt halten** auf der mittleren **Stopp**-Taste
        aktiviert den **Aktiven Rotationsmodus** (das Symbol wechselt zu einem
        hervorgehobenen Globus).

    -   **Pfeil kurz drücken**: Erhöht die Drehgeschwindigkeit in diese
        Richtung.

    -   **Pfeil gedrückt halten**: Dreht gleichmäßig, solange die Taste
        gedrückt bleibt.

    -   **Auswählen kurz drücken**: Stoppt die Drehung, bleibt aber im Aktiven
        Rotationsmodus.

    -   **Auswählen gedrückt halten** oder **Zurück** drücken: Beendet den
        Aktiven Rotationsmodus.

-   **Schnitt-Schieberegler**: Fokussieren Sie den Schieberegler und drücken
    Sie **Auswählen**, um die Vorwärtsanimation zu starten oder zu stoppen,
    oder nutzen Sie **Links / Rechts** für manuelle Schritte.

-   **Einstellungen**: Mit **Hoch / Runter** wechseln Sie Zeile für Zeile. Bei
    Schiebereglern aktiviert **Auswählen** den Bearbeitungsmodus; **Links /
    Rechts** ändern den Wert, **Auswählen** oder **Zurück** beenden ihn.

## XR (WebXR & Android XR)

-   **Starten & Beenden**: OpenXR-Headsets starten auf einer 2D-Startseite mit
    **Enter XR**, **2D App View**, Einstellungen, Hilfe und Sprache. Tippen Sie
    in WebXR auf die XR-Schaltfläche für AR (Passthrough) oder VR (undurchsichtig).
    **Exit XR** auf dem schwebenden Panel beendet den XR-Modus.

-   **Zeigen & Kneifen**: Richten Sie den Strahl einer Hand auf eine Taste des
    schwebenden Panels und kneifen Sie zum Klicken.

-   **Einhändiges Ziehen**: Wendet den aktiven Modus aus dem Menü **Mode** an
    (`R3`, `R4`, `R5`, `Zolly`, `Move` oder `Scale`).

-   **Schwung & Stopp**: Eine Schwungbewegung im Rotationsmodus startet eine
    kontinuierliche Drehung; erneutes Greifen des Polytops stoppt sie.

-   **Zweihändiges Kneifen**: Mit beiden Händen gleichzeitig greifen, um das
    Polytop im 3D-Raum zu skalieren und zu verschieben.

-   **Schwebendes Menüpanel**:

    -   **Obere Griffleiste**: Ziehen Sie die Leiste am oberen Rand, um das
        Panel zu verschieben. Es dreht sich automatisch zu Ihnen.

    -   **Zeile 1**: **Mode** (`R3`, `R4`, `R5`, `Zolly`, `Move`, `Scale`),
        **Dim** (`2D`–`5D`), **Polytope** (alle 8 regulären Polytope; ein
        Wechsel schaltet den Schnitt aus), **Orient** (`Vertex`, `Edge`,
        `Face`, `3-Cell`, `Stop Spin`, `Reset`) und **Exit XR**.

    -   **Zeile 2**: Kontrollkästchen **Slice** für den 3D-Schnitt, die Tasten
        **−** und **+** für die Animationsgeschwindigkeit (pausiert bis
        `1×`–`3×`) sowie ein breiter **Schnitt-Schieberegler**.
