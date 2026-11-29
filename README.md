# Leggio

<img src="Assets/icon.png" width="128" alt="Icona di Leggio">

Un lettore PDF per Mac, nativo e leggero, pensato per file molto grandi (libri da centinaia di MB e oltre mille pagine).

Niente account, abbonamenti o servizi in background. Leggio non modifica mai i PDF.

## Funzioni

- **Viste:** pagina singola, due pagine, due pagine con copertina. Tutte con o senza scorrimento continuo.
- **Trackpad:** pinch, scorrimento libero in ogni direzione, doppio tocco con due dita per lo zoom.
- **Indice** nella barra laterale, con il capitolo corrente evidenziato.
- **Ricerca** in tutto il documento, a partire dalla pagina aperta.
- **Selezione e copia** del testo, link, indietro/avanti, stampa, schede e file recenti.
- Ricorda pagina, zoom e vista di ogni PDF.

| Scorciatoia | Azione |
|---|---|
| ⌘1 / ⌘2 / ⌘3 | Pagina singola / due pagine / due pagine con copertina |
| ⌘4 | Scorrimento continuo |
| ⌘8 / ⌘9 | Adatta alla larghezza / alla pagina |
| ⌘+ / ⌘- / ⌘0 | Ingrandisci / riduci / dimensioni reali |
| ⌘F, ⌘G, ⇧⌘G | Cerca, risultato successivo, precedente |
| ⌥⌘G | Vai alla pagina |
| ⌘[ / ⌘] | Indietro / avanti |
| ⌥⌘S | Mostra o nascondi l'indice |

## Compilazione

Servono un Mac con Apple Silicon, macOS 14 o successivo e i Command Line Tools (`xcode-select --install`). Xcode non è necessario.

```bash
./build.sh
```

L'app viene creata in `build/Leggio.app`. È firmata solo localmente e non è notarizzata da Apple.

## Come funziona

- L'interfaccia è in Swift e AppKit.
- [PDFium](https://pdfium.googlesource.com/pdfium/) disegna le pagine, divise in riquadri, su un thread separato. Durante il pinch la GPU ingrandisce i riquadri già pronti e quelli nitidi li sostituiscono alla fine del gesto.
- Le immagini sono `IOSurface`, condivise con la GPU per non tenerle due volte in memoria.
- PDFKit si occupa di indice, testo, selezione e ricerca.

## Test

```bash
Tests/run.sh documento.pdf
```

I test aprono la vera finestra dell'app e provano viste, zoom, scorrimento, indice, selezione e ricerca. Serve un PDF lungo, con testo selezionabile, che contenga le parole "emoglobina" e "ipertensione".

## Icona

```bash
swift Assets/icon.swift /tmp/Leggio.iconset
```

```bash
iconutil -c icns /tmp/Leggio.iconset -o Assets/Leggio.icns
```

## Limiti

- I PDF protetti da password non sono supportati.
- Non si possono aggiungere evidenziazioni o note.

## Componenti di terze parti

`Vendor/pdfium` contiene la build di PDFium per Apple Silicon di [pdfium-binaries](https://github.com/bblanchon/pdfium-binaries). Le licenze sono in `Vendor/pdfium/LICENSE` e `Vendor/pdfium/licenses`.
