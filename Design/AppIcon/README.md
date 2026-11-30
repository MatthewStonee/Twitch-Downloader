# Twitch Downloader app icon

The production icon is `Twitch Downloader/AppIcon.icon`, a native Icon Composer document. Open it with Icon Composer to edit its vector layers and Liquid Glass properties.

The icon keeps the violet background, white download arrow, and speech-bubble tray from the generated concepts. The arrow and tray are separate SVG layers in separate glass groups. The background gradient, highlights, translucency, shadows, and icon mask are supplied by Apple's renderer. No rendered glass effects are baked into the SVGs.

The app already selects `AppIcon` as its icon name, and the source lives in the folder-synced app target. Xcode compiles the layered icon and generates the fallback `.icns` for the macOS 14 deployment target. No build settings or minimum OS version were changed.

`Previews/` contains exports from Apple's Icon Composer renderer, not generated approximations. To regenerate a preview, run the `ictool` bundled inside Icon Composer, using absolute paths for the input and output:

```sh
"/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" \
  "/absolute/path/to/Twitch Downloader/AppIcon.icon" \
  --export-image --output-file "/absolute/path/to/preview.png" \
  --platform macOS --rendition Default \
  --width 1024 --height 1024 --scale 1 --design-generation 27
```

The generated concept PNGs and their exact prompts remain here for reference. They are outside the app's source folder and are not shipped in the app.

Apple references: [Icon Composer workflow](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer), [Create icons with Icon Composer](https://developer.apple.com/videos/play/wwdc2025/361/).
