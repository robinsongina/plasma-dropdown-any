# Tile pairs layout picker with drag-and-drop

Improve Tile pairs so adding/editing a tile opens an in-plasmoid dialog with layout templates (9 cards as in the reference image) and the user drags a window class from a dialog-side list onto layout cells; existing 2-window tile pairs migrate preserving their shortcut, split and settings.

## Specs

- S1: "Vamos a mejorar en tile pairs, cuando se vaya agregar uno abra una ventana dentro del plasmaiod y que muestre varios layouts ejemplo [Image #1] y que el usuario arrastre la window class que va configurar en el layout"
- S2: Layout set chosen by the user: "Los 9 de la imagen" — templates: full; 2 equal columns; 3 equal columns; 2 equal rows (vertical split, also needed to preserve migrated vertical pairs); 1:2:1 columns (25/50/25); 4 equal columns; 2x2 grid; fill + narrow side (75/25); 4x2 grid (8 cells).
- S3: Drag source chosen by the user: "Lista en el diálogo" — the dialog shows detected window classes in a side list; dragging a class onto a cell assigns it; an editable combo per cell remains as fallback.
- S4: Compatibility chosen by the user: "Migrar y conservar" — each existing tile pair (tileClassLeft<n>/tileClassRight<n>, splitPercent, orientation horizontal/vertical) becomes a layout of 2 cells (cols2 / rows2) preserving shortcut, splitPercent and all per-tile settings (width/height %, screen, opacity, allDesktops, autoHide, direction, animation style/duration).
- S5: Per-tile existing settings and shortcut stay editable in the tile row; the layout itself is shown as a preview and edited by reopening the dialog.

## Tasks

- T1: Extend config-helper.sh load/save with tileLayout<n> and tileClasses<n> (JSON array), legacy pair fallback/migration, legacy keys kept in sync for compatibility — S2, S4 — inline — commit: 90ed2c9
- T2: Generalize KWin script tile config/geometry/toggle/hide/autoHide/registration/shortcut list for N-cell layouts with template definitions — S2, S4 — inline — commit: 90ed2c9
- T3: Add ConfigEditor tile layout dialog with 9 template cards, window-class drag list, cell drop areas and editable fallback combos; replace add/edit tile row UI with preview + edit dialog — S1-S3, S5 — inline — commit: 95f3b29
- T4: Verify load/save migration, live toggling geometry, QML render of dialog, and update README if needed — S4-S5 — inline — commit: 95f3b29

## Log

- L1: "Vamos a mejorar en tile pairs, cuando se vaya agregar uno abra una ventana dentro del plasmaiod y que muestre varios layouts ejemplo [Image #1] y que el usuario arrastre la window class que va configurar en el layout"
- L2: User answers: layouts "Los 9 de la imagen"; drag source "Lista en el diálogo"; compatibility "Migrar y conservar".
- L3: Implemented in `90ed2c9` (backend/config + KWin script) and `95f3b29` (ConfigEditor dialog + README). Verified: config-helper temp load/save migration & roundtrip (cols2/rows2 from legacy, grid4x2 classes), offscreen render of tile tab previews and dialog, QTest drag-drop of kitty into a layout cell (combo sync), qmllint/node/bash checks, unittest suite 8 OK, install.sh script plasmoid and unchanged live save.
