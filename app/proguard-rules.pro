# Keep Sherpa-ONNX JNI bindings
-keep class com.k2fsa.sherpa.onnx.** { *; }
-dontwarn com.k2fsa.sherpa.onnx.**

# Keep LlamaTranslator native methods & JNI callback interface
-keep class com.bilingual.subtitle.llm.LlamaTranslator {
    native <methods>;
}
-keep interface com.bilingual.subtitle.llm.LlamaTranslator$NativeTokenCallback {
    *;
}
-keep class * implements com.bilingual.subtitle.llm.LlamaTranslator$NativeTokenCallback {
    *;
}
