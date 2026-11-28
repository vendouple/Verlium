Vendored copy of flutter_inappwebview_android 1.1.3 (Apache-2.0, see LICENSE).

Only change: android/build.gradle uses getDefaultProguardFile('proguard-android-optimize.txt'),
because Android Gradle Plugin 9 rejects 'proguard-android.txt'. Remove this folder and the
dependency_overrides entry in app/pubspec.yaml once upstream ships a fix (1.2.0 stable).
