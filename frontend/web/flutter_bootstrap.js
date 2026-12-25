// Starts the app. `flutter build web` and `flutter run` fill in the two placeholders.
{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    // Text in a script the bundled font lacks (and emoji) makes the engine download a
    // font. From the app's own origin, not from Google's: the folder is filled by
    // `make -C frontend fonts`. A browser fetches a font only when it shows text that
    // needs it.
    fontFallbackBaseUrl: "fallback-fonts/",
    // Opt into WebAssembly on Safari (26.2+) and Firefox (147+) alongside Chromium.
    // Older browsers or browsers without the required WebAssembly features still fall
    // back to the JavaScript build.
    wasmAllowList: {
      blink: true,
      webkit: true,
      gecko: true,
    },
  },
});
