One Browser app icon in Lagoon colors (13 Dec 2026): the glass coral artwork in
teal on pale aqua (light) and bright aqua on deep teal (dark). Original artwork.

one-browser-icon-1024.png          Master, 1024 x 1024, full square (Apple adds the rounded corners).
one-browser-icon-dark-1024.png     Dark look.
preview-rounded-light-dark.png     How both look with the iPhone corner shape.
apple-layers/                      Separate layers for Apple's Icon Composer, light and dark, SVG and PNG:
                                   1 background, 2 glass lens, 3 coral. Drop them in as three groups;
                                   Icon Composer then adds the real Liquid Glass light, refraction and the
                                   clear and tinted looks.
android/                           Adaptive icon (Android 8 and later): background, foreground and monochrome
                                   (themed icons), 432 x 432 px = 108 dp at xxxhdpi. The same artwork as the
                                   iPhone icon fills the visible 72 dp area; the coral stays inside the 66 dp
                                   safe circle. ic_launcher.xml shows how the layers fit together.
                                   preview-rounded-square.png shows it on the home screen.
android/legacy/                    Rounded-square PNGs for older launchers (Android 7 and earlier), 48 to 192 px.
android/play-store-512.png         Full-square 512 icon for the Play Store listing (Google rounds it).
The Icon Composer file is ios/PrivacyBrowser/AppIcon.icon, rebuilt from these Lagoon layers (15 Dec 2026;
replaces the old coral-colored CoralBrowser.icon that was only on the Mac). It has three groups, front to back:
coral (glass), glass lens (glass, translucent), background (no glass), each with a dark-look image. Because it
is named AppIcon, Xcode 26 and later uses it instead of the AppIcon set in Assets.xcassets and makes the
older-iOS icons from it. Open it in Icon Composer to adjust the glass, then commit the saved file. The tinted iPhone icon and the Android monochrome icon have no color, so they
stay the same.

In this repository: the iPhone icon is in ios/PrivacyBrowser/Assets.xcassets/AppIcon.appiconset (light, dark
and tinted). The Android icon is in android/app/src/main/res (mipmap-* and mipmap-anydpi-v26/ic_launcher.xml),
the same shape as iPhone, with a themed version and no round icon.
