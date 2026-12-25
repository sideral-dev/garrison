---
name: add-component
description: Add a UI component to the garrison Flutter app from Material 3 (package:material_ui), or write a shared widget when Material has none. Use before writing any new widget by hand, and before adding a UI package.
---

# Add a UI component

Paths below are in `frontend/`. Pick the source, in this order:

1. **Material 3** (`package:material_ui/material_ui.dart`). It works on every platform
   and follows the app's theme. Check the catalogue at
   https://api.flutter.dev/flutter/material/material-library.html before writing
   anything. Buttons: `FilledButton` (the main action), `OutlinedButton`, `TextButton`,
   `IconButton` (always with a `tooltip`).
2. **A shared widget of the app** in `lib/ui/core/widgets/` (`AppScreen`, `ErrorText`,
   `LoadingSpinner`). Use it where it fits.
3. **A new shared widget**, only when two features need the same composition:
   `lib/ui/core/widgets/<name>.dart`. It takes data and callbacks, never a repository
   or a view model. A widget only one feature uses stays in that feature's `views/`.
4. **A package**, only when Material has nothing: prefer one published by `flutter.dev`.
   Any other publisher needs operator approval. Add it with
   `make -C frontend add PACKAGE=<name>`: it is pinned exactly and its agent skills are
   installed. Import it in one file and list it in `_confined` in
   `test/architecture_test.dart`.

Then:

- Restyle through the theme (`lib/ui/core/themes/app_theme.dart`) so every use changes
  together. A colour value outside `lib/ui/core/themes/` fails the architecture test.
- Tap targets are at least 48 by 48 and everything that can be tapped has a label
  (`tooltip`, visible text or `Semantics`). The accessibility tests check both.
- Prefer `const` constructors and small widget classes over helper methods that return
  widgets: Flutter can then skip rebuilding them.
- `make -C frontend check-fast`: the dead-code check fails on a widget nobody uses yet,
  so add it together with the screen that uses it. Check the web size in `make check`.
