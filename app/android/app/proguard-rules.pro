# 2.0.0: R8 shrinks release builds. Keep what is only reached from native code or by reflection, which R8 can't see.

# media_kit: libmpv and the video output call these from C through JNI, and the plugin reads FlutterJNI reflectively.
-keep class com.alexmercerind.** { *; }
-keepclassmembers class io.flutter.embedding.engine.FlutterEngine {
  private io.flutter.embedding.engine.FlutterJNI flutterJNI;
}

# flutter_inappwebview: JavaScript bridge methods are called by the WebView by name.
-keep class com.pichillilorenzo.flutter_inappwebview_android.** { *; }
-keepclassmembers class * {
  @android.webkit.JavascriptInterface <methods>;
}

# Optional classes some plugins reference but never ship.
-dontwarn com.google.android.play.core.**
-dontwarn javax.annotation.**
