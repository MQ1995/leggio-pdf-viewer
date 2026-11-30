# Leggio

<img src="Assets/icon.png" width="128" alt="Leggio icon">

A small, native PDF reader for Mac, made for very large files: books of hundreds of megabytes and over a thousand pages.

No accounts, subscriptions or background services. Leggio never modifies your PDFs. *Leggio* is Italian for "book stand".

## Features

- **Page layouts:** single page, two pages, or two pages with a cover, each with or without continuous scrolling.
- **Trackpad:** pinch to zoom, free scrolling in every direction, and a two-finger double tap to zoom.
- **Sidebar:** table of contents that follows the current chapter, page thumbnails, and bookmarks.
- **Search:** covers the whole document, starting from the current page, and finds phrases that wrap onto the next line. Step through the results, or pick one from a list grouped by chapter, with the text around each match. Marks on the scroll bar show where the results are.
- **Automatic reload:** when a PDF changes on disk, Leggio loads the new version and keeps your place.
- **Copy without line breaks:** copies text as whole paragraphs, without the line breaks of the page layout. Lists and headings stay separate.
- **Context menu:** right-click a word or phrase to look it up, find it in the document, or search for it with Google.
- **The basics:** text selection and copying, links, back and forward, printing, tabs, and recent files.
- **Memory:** Leggio remembers the page, zoom and layout of each PDF.

| Shortcut | Action |
|---|---|
| ⌘1 / ⌘2 / ⌘3 | Single page / two pages / two pages with cover |
| ⌘4 | Continuous scroll |
| ⌘8 / ⌘9 | Fit width / fit page |
| ⌘+ / ⌘- / ⌘0 | Zoom in / zoom out / actual size |
| ⌘F, ⌘G, ⇧⌘G | Find, next result, previous result |
| Return, ⇧Return | In the search field: next result, previous result |
| Esc | Close the search |
| ⇧⌘C | Copy without line breaks |
| ⇧⌘D | Look up the selection |
| ⌘E | Find the selection in the document |
| ⇧⌘L | Search for the selection with Google |
| ⌥⌘G | Go to page |
| ⌘[ / ⌘] | Back / forward |
| ⌘D | Add or remove a bookmark |
| ⌥⌘2 / ⌥⌘3 / ⌥⌘5 | Thumbnails / table of contents / bookmarks |
| ⌥⌘S | Show or hide the sidebar |

To rename a bookmark, double-click it. To delete one, select it and press Delete. Both are also in its context menu.

## Building

You need a Mac with Apple silicon, macOS 14 or later, and the Command Line Tools (`xcode-select --install`). Xcode isn't required.

```bash
./build.sh
```

This creates `build/Leggio.app`. The app is only signed locally and isn't notarized by Apple.

## How it works

- **Interface:** Swift and AppKit.
- **Rendering:** [PDFium](https://pdfium.googlesource.com/pdfium/) draws pages as tiles on a separate thread. While you pinch, the GPU scales the tiles that are already there. Sharp ones replace them when the gesture ends.
- **Memory use:** tiles are `IOSurface`s shared with the GPU, so they aren't stored twice.
- **Text:** PDFKit handles the table of contents, text, selection and search. It also draws the thumbnails on a low-priority thread, because PDFium can only do one thing at a time.
- **Copying paragraphs:** the text in a PDF doesn't say which line breaks end a paragraph. Leggio works it out from the lines' positions: indents, spacing, text size, and whether the next word would have fitted. If it's unclear, as in some tables, it keeps the line break. For words split by a hyphen, it uses the dictionaries in macOS, so rare words can be joined incorrectly.
- **Reloading:** Leggio reads a temporary APFS clone of each PDF. Cloning is instant and uses no extra space until the original changes. If another program overwrites the original, the open document isn't affected. Leggio loads a new version only when the file has stopped changing, ends like a complete PDF, and opens correctly. On disks that don't support cloning, it reads the original directly, so overwriting an open file there isn't safe.
- **Bookmarks:** these are stored in `~/Library/Application Support/Leggio/bookmarks.json`. They stay with a PDF when it's replaced by a new version, and macOS can usually find them again if it's moved. They refer to page numbers, so they can point to the wrong page if a new version adds or removes pages.

## Tests

```bash
Tests/run.sh document.pdf
```

The tests open the app's real window. They check layouts, zooming, scrolling, the sidebar, selection, search, bookmarks and reloading. Use a long PDF with selectable text. The bookmark and reload tests use their own temporary files. The speed checks depend on your Mac and the PDF.

To save screenshots too, add a folder that already exists:

```bash
Tests/run.sh document.pdf screenshots
```

## Icon

The icon is drawn by a script. To regenerate it:

```bash
swift Assets/icon.swift /tmp/Leggio.iconset
```

```bash
iconutil -c icns /tmp/Leggio.iconset -o Assets/Leggio.icns
```

## Limitations

- Password-protected PDFs aren't supported.
- You can't add highlights or notes.

## License

Leggio is available under the [MIT License](LICENSE).

`Vendor/pdfium` isn't covered by that license. It contains the Apple silicon build of PDFium from [pdfium-binaries](https://github.com/bblanchon/pdfium-binaries), and its licenses are in `Vendor/pdfium/LICENSE` and `Vendor/pdfium/licenses`.
