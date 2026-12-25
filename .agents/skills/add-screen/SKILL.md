---
name: add-screen
description: Add a screen or route to the garrison Flutter app for iOS, Android, web and desktop, with translations and unit, widget and end-to-end tests. Use when the app gains a page, a route, or a user-visible flow.
---

# Add a screen

Reference: the sign-in screen (`lib/ui/features/auth/`) and the home screen
(`lib/ui/features/home/`). Paths below are in `frontend/`. Read
`frontend/.agents/skills/flutter-apply-architecture-best-practices` first.

1. **Data** (only if the screen needs new data): a method on a repository in
   `lib/data/repositories/` that calls `ApiClient.send` and returns a `Result` of a
   domain model (`lib/domain/models/`), marked `@useResult`. A new API operation:
   `add-endpoint` skill first. Read "Errors" in `frontend/AGENTS.md` before writing it.
2. **View model** `lib/ui/features/<feature>/view_models/<name>_view_model.dart`: a
   `ChangeNotifier` that takes its repositories in the constructor and exposes one
   `Command` (`lib/utils/command.dart`) per user action, plus the state the view shows.
   No widgets, no `BuildContext`.
3. **View** `lib/ui/features/<feature>/views/<name>_screen.dart`:
   - Takes the view model in its constructor and rebuilds with `ListenableBuilder`.
   - A screen outside the signed-in shell wraps its content in `AppScreen`.
   - Text from `context.l10n`. Add the keys to `lib/l10n/app_en.arb` (with a
     description) and `lib/l10n/app_pt.arb`, then `make generate`.
   - Errors with `l10n.errorMessage(error)`, in an `ErrorText` next to the control.
   - A callback that starts a command: `onPressed: () => unawaited(command.execute())`.
   - Colours and text styles from `Theme.of(context)`. Layout from the window width
     (`LayoutBuilder`), never the platform.
   - A key from `lib/ui/core/keys.dart` on every interactive widget and on every text a
     test reads. Add new keys there.
4. **Route** in `lib/routing/router.dart`: a path constant in `routes.dart` and a
   `GoRoute` whose builder creates the view model in a `ViewModelHost`. A screen that
   needs a session goes inside the `ShellRoute` and redirects signed-out people, as the
   home route does.
5. **Unit tests** for the view model and the repository in `test/`, with `FakeApi` and
   the fakes in `testing/`.
6. **Widget tests** in `test/ui/`: start the whole app with `pumpApp` (`testing/`),
   find by key, cover the error states (the server down, a refusal, a body that
   breaks the contract). Add the screen to `_screens` in
   `test/ui/accessibility_test.dart`: it is then checked against the accessibility
   guidelines in both themes and sizes, and for text that is not translated.
7. **End-to-end** in `integration_test/e2e_test.dart`, with `e2eTest`, `startApp` and
   `tester.waitFor` from `support/harness.dart`: the flow against the real API.
8. **Check**: `make -C frontend check`, then `make e2e` from the repo root. Try it on
   Android (`make dev-android`) when the layout differs on phones. Keep this change's
   new plan in `docs/plans/` accurate (never edit an earlier plan).
