# The network engine is Go code reached through JNI (gomobile); keep its Java side whole.
-keep class go.** { *; }
-keep class onecore.** { *; }
# Tor runs through JNI and its control library.
-keep class org.torproject.jni.** { *; }
-keep class net.freehaven.tor.control.** { *; }
# Lets Google Play's crash reports show the right lines, with the code map in the bundle.
-keepattributes SourceFile,LineNumberTable
