# Poolland release keep rules (R8 minify + resource shrinking).
#
# The Dart side is AOT-compiled by Flutter and unaffected by R8. These rules
# protect the Java/Kotlin surfaces that are reached reflectively, by
# manifest-declared class name, or through plugin registration, so shrinking
# cannot strip or rename them. Everything else (AndroidX, Material, unused
# library code) is still shrunk away.

# Generic reflection metadata (Gson, generics, annotations).
-keepattributes Signature
-keepattributes *Annotation*
-keepattributes EnclosingMethod
-keepattributes InnerClasses
-keepattributes Exceptions

# Flutter embedding + generated plugin registrant.
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Our own code: MainActivity and the opt-in SmsReceivedReceiver are named in
# the manifest / ComponentName, and the receiver is toggled at runtime.
-keep class com.poolland.app.** { *; }

# flutter_local_notifications: scheduled-notification receivers are declared
# in its manifest and notification payloads are (de)serialised with Gson.
-keep class com.dexterous.** { *; }
-keep class com.google.gson.** { *; }
-keep class * extends com.google.gson.TypeAdapter
-keep class * implements com.google.gson.TypeAdapterFactory
-keep class * implements com.google.gson.JsonSerializer
-keep class * implements com.google.gson.JsonDeserializer

# local_auth (AndroidX Biometric prompt).
-keep class androidx.biometric.** { *; }

# file_picker / share_plus plugin entry points.
-keep class com.mr.flutter.plugin.filepicker.** { *; }
-keep class dev.fluttercommunity.plus.share.** { *; }

# Kotlin runtime metadata used by reflection-based plugin code.
-keep class kotlin.Metadata { *; }
-dontwarn kotlin.**

# The Flutter embedding's deferred-components support
# (PlayStoreDeferredComponentManager, FlutterPlayStoreSplitApplication)
# references Play Core split-install classes. This app does not use deferred
# components or ship Play Core, so R8 must not fail on those references.
# (The former Play Billing / Error Prone / Checker Framework -dontwarn lines
# were leftovers: R8 reports no other missing classes without them.)
-dontwarn com.google.android.play.core.**
