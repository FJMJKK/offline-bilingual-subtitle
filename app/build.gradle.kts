plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "com.bilingual.subtitle"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.bilingual.subtitle"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "1.0.0"

        // 僅針對 ARMv8/v9 64-bit 裝置編譯（HUAWEI Pura 70 Ultra / Kirin 9010）
        ndk {
            abiFilters += listOf("arm64-v8a") //"arm64-v8a","x86_64"
        }

        externalNativeBuild {
            cmake {
                // ARMv8.2+dotprod+fp16 flags are applied per-ABI in CMakeLists.txt (arm64-v8a only)
                cFlags += listOf(
                    "-O3"
                )
                cppFlags += listOf(
                    "-std=c++17",
                    "-O3",
                    "-fexceptions"
                )
                arguments += listOf(
                    "-DANDROID_STL=c++_shared",
                    "-DANDROID_PLATFORM=android-26",
                    "-DGGML_OPENMP=OFF",
                    "-DGGML_NATIVE=OFF",
                    "-DBUILD_SHARED_LIBS=OFF"
                )
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
        debug {
            // Debug 模式仍維持 C++ Release 最佳化以確保本地 LLM 推論速度
            externalNativeBuild {
                cmake {
                    arguments += "-DCMAKE_BUILD_TYPE=Release"
                }
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    androidResources {
        // 避免 AAPT 壓縮 ONNX / GGUF 模型檔，加速首次啟動解壓至 filesDir
        noCompress += listOf("onnx", "gguf", "txt")
    }

    packaging {
        jniLibs {
            // 解決 sherpa-onnx 預編譯 .aar 與 NDK c++_shared 重複打包衝突
            pickFirsts += "**/libc++_shared.so"
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

dependencies {
    // 第一階段 ASR：官方預編譯 Sherpa-ONNX Android .aar
    // 請從 https://github.com/k2-fsa/sherpa-onnx/releases 下載 sherpa-onnx-v*.aar 並放入 app/libs/
    implementation(fileTree(mapOf("dir" to "libs", "include" to listOf("*.aar"))))

    // AndroidX Core & Lifecycle
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.activity.compose)

    // Coroutines（雙協程管線：Dispatchers.IO + 單執行緒 LLM 佇列）
    implementation(libs.kotlinx.coroutines.android)

    // Jetpack Compose (Material 3)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.graphics)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    implementation(libs.androidx.material.icons.extended)

    debugImplementation(libs.androidx.ui.tooling)
}
