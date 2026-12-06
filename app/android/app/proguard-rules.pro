# Flutter's Gradle plugin enables R8 for release builds and adds this file.

# razorpay_flutter (ADR-12, docs/v1/allowed-apis.md "Razorpay")
-keepattributes *Annotation*
-dontwarn com.razorpay.**
-keep class com.razorpay.** {*;}
-optimizations !method/inlining/
-keepclasseswithmembers class * {
  public void onPayment*(...);
}
