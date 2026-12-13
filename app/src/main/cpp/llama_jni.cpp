#include <jni.h>
#include <android/log.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "llama.h"

namespace {

constexpr const char *LOG_TAG = "LlamaJNI";

constexpr jint STATUS_OK = 0;
constexpr jint STATUS_CANCELLED = 1;
constexpr jint STATUS_INVALID_HANDLE = -1;
constexpr jint STATUS_TOKENIZE_ERROR = -2;
constexpr jint STATUS_CONTEXT_OVERFLOW = -3;
constexpr jint STATUS_DECODE_ERROR = -4;
constexpr jint STATUS_CALLBACK_ERROR = -5;

struct LlamaHandle {
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    const llama_vocab *vocab = nullptr;
    int32_t n_ctx = 2048;
    int32_t n_batch = 512;
    int32_t n_threads = 4;
    std::atomic<bool> cancel_requested{false};
    std::mutex infer_mutex;
};

std::once_flag g_backend_init_flag;

void android_llama_log_callback(ggml_log_level level, const char *text, void * /*user_data*/) {
    if (text == nullptr) {
        return;
    }
    int prio = ANDROID_LOG_DEBUG;
    switch (level) {
        case GGML_LOG_LEVEL_ERROR:
            prio = ANDROID_LOG_ERROR;
            break;
        case GGML_LOG_LEVEL_WARN:
            prio = ANDROID_LOG_WARN;
            break;
        case GGML_LOG_LEVEL_INFO:
            prio = ANDROID_LOG_INFO;
            break;
        case GGML_LOG_LEVEL_DEBUG:
        case GGML_LOG_LEVEL_CONT:
        case GGML_LOG_LEVEL_NONE:
        default:
            return; // 避免在即時字幕推論期間刷爆 Logcat
    }
    __android_log_print(prio, LOG_TAG, "%s", text);
}

void ensure_backend_initialized() {
    std::call_once(g_backend_init_flag, []() {
        llama_log_set(android_llama_log_callback, nullptr);
        llama_backend_init();
        __android_log_print(ANDROID_LOG_INFO, LOG_TAG, "llama_backend_init completed");
    });
}

/**
 * 計算緩衝區開頭完整 UTF-8 字元序列的位元組長度。
 * 繁體中文在 UTF-8 佔 3 bytes，BPE tokenizer 有時會將單一中文字拆成多個 token 輸出；
 * 透過先累積至完整 UTF-8 code point 邊界再回傳 Kotlin，可避免打字機串流出現亂碼 ()。
 */
size_t utf8_complete_prefix_len(const std::string &buf) {
    size_t i = 0;
    const size_t n = buf.size();
    while (i < n) {
        const unsigned char c = static_cast<unsigned char>(buf[i]);
        size_t char_len = 0;
        if ((c & 0x80) == 0x00) {
            char_len = 1;
        } else if ((c & 0xE0) == 0xC0) {
            char_len = 2;
        } else if ((c & 0xF0) == 0xE0) {
            char_len = 3;
        } else if ((c & 0xF8) == 0xF0) {
            char_len = 4;
        } else {
            // 非預期位元組：略過 1 byte 避免緩衝區卡死
            i += 1;
            continue;
        }

        if (i + char_len > n) {
            break;
        }
        i += char_len;
    }
    return i;
}

/**
 * 以 jbyteArray (標準 UTF-8) 回傳 token 片段給 Kotlin，
 * 徹底避開 JNI NewStringUTF 對於 4-byte UTF-8 (Modified UTF-8) 的崩潰風險。
 */
bool emit_bytes_to_kotlin(
    JNIEnv *env,
    jobject callback,
    jmethodID on_token_bytes_mid,
    const char *data,
    size_t len
) {
    if (len == 0) {
        return true;
    }
    jbyteArray byte_array = env->NewByteArray(static_cast<jsize>(len));
    if (byte_array == nullptr) {
        return false;
    }
    env->SetByteArrayRegion(
        byte_array,
        0,
        static_cast<jsize>(len),
        reinterpret_cast<const jbyte *>(data)
    );
    env->CallVoidMethod(callback, on_token_bytes_mid, byte_array);
    env->DeleteLocalRef(byte_array);

    if (env->ExceptionCheck()) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "Exception thrown in Kotlin onTokenBytes callback");
        return false;
    }
    return true;
}

std::string token_to_piece_bytes(const llama_vocab *vocab, llama_token token) {
    char stack_buf[256];
    int32_t n = llama_token_to_piece(vocab, token, stack_buf, sizeof(stack_buf), 0, /*special=*/false);
    if (n >= 0) {
        return std::string(stack_buf, static_cast<size_t>(n));
    }
    // 若單一 token 超過 stack_buf，動態配置足夠大小
    const int32_t needed = -n;
    std::vector<char> heap_buf(static_cast<size_t>(needed));
    n = llama_token_to_piece(vocab, token, heap_buf.data(), needed, 0, /*special=*/false);
    if (n <= 0) {
        return {};
    }
    return std::string(heap_buf.data(), static_cast<size_t>(n));
}

} // namespace

extern "C" {

/**
 * 載入 GGUF 模型並建立推論 Context（純 CPU，預設 n_threads = 4 鎖定 Kirin 9010 大核心）
 */
JNIEXPORT jlong JNICALL
Java_com_bilingual_subtitle_llm_LlamaTranslator_nativeLoadModel(
    JNIEnv *env,
    jobject /*thiz*/,
    jstring j_model_path,
    jint n_ctx,
    jint n_threads
) {
    if (j_model_path == nullptr) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "model_path is null");
        return 0;
    }

    ensure_backend_initialized();

    const char *model_path_cstr = env->GetStringUTFChars(j_model_path, nullptr);
    if (model_path_cstr == nullptr) {
        return 0;
    }
    std::string model_path(model_path_cstr);
    env->ReleaseStringUTFChars(j_model_path, model_path_cstr);

    const int32_t safe_ctx = std::max<int32_t>(512, n_ctx);
    const int32_t safe_threads = std::max<int32_t>(1, n_threads);
    const int32_t safe_batch = std::min<int32_t>(safe_ctx, 512);

    __android_log_print(
        ANDROID_LOG_INFO,
        LOG_TAG,
        "Loading GGUF model: %s (n_ctx=%d, n_batch=%d, n_threads=%d)",
        model_path.c_str(),
        safe_ctx,
        safe_batch,
        safe_threads
    );

    llama_model_params model_params = llama_model_default_params();
    model_params.n_gpu_layers = 0; // 純 CPU 推論，避免非高通 GPU 驅動相容問題（load_mode 維持預設）

    llama_model *model = llama_model_load_from_file(model_path.c_str(), model_params);
    if (model == nullptr) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "Failed to load model: %s", model_path.c_str());
        return 0;
    }

    llama_context_params ctx_params = llama_context_default_params();
    ctx_params.n_ctx = static_cast<uint32_t>(safe_ctx);
    ctx_params.n_batch = static_cast<uint32_t>(safe_batch);
    ctx_params.n_ubatch = static_cast<uint32_t>(safe_batch);
    ctx_params.n_threads = safe_threads;
    ctx_params.n_threads_batch = safe_threads;
    ctx_params.no_perf = true;

    llama_context *ctx = llama_init_from_model(model, ctx_params);
    if (ctx == nullptr) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "Failed to initialize llama_context");
        llama_model_free(model);
        return 0;
    }

    auto *handle = new LlamaHandle();
    handle->model = model;
    handle->ctx = ctx;
    handle->vocab = llama_model_get_vocab(model);
    handle->n_ctx = safe_ctx;
    handle->n_batch = safe_batch;
    handle->n_threads = safe_threads;

    __android_log_print(ANDROID_LOG_INFO, LOG_TAG, "Model & context initialized successfully");
    return reinterpret_cast<jlong>(handle);
}

/**
 * 執行單句翻譯並透過 NativeTokenCallback.onTokenBytes(byte[]) 即時串流回傳繁體中文 Token
 */
JNIEXPORT jint JNICALL
Java_com_bilingual_subtitle_llm_LlamaTranslator_nativeGenerateStream(
    JNIEnv *env,
    jobject /*thiz*/,
    jlong handle_ptr,
    jstring j_prompt,
    jint max_tokens,
    jfloat temperature,
    jfloat top_p,
    jint top_k,
    jfloat repeat_penalty,
    jobject callback
) {
    if (handle_ptr == 0 || j_prompt == nullptr || callback == nullptr) {
        return STATUS_INVALID_HANDLE;
    }

    auto *handle = reinterpret_cast<LlamaHandle *>(handle_ptr);
    std::lock_guard<std::mutex> lock(handle->infer_mutex);

    if (handle->model == nullptr || handle->ctx == nullptr || handle->vocab == nullptr) {
        return STATUS_INVALID_HANDLE;
    }

    handle->cancel_requested.store(false, std::memory_order_relaxed);

    // 取得 Kotlin Callback 方法 ID：void onTokenBytes(byte[] utf8Bytes)
    jclass callback_cls = env->GetObjectClass(callback);
    if (callback_cls == nullptr) {
        return STATUS_CALLBACK_ERROR;
    }
    jmethodID on_token_bytes_mid = env->GetMethodID(callback_cls, "onTokenBytes", "([B)V");
    env->DeleteLocalRef(callback_cls);
    if (on_token_bytes_mid == nullptr) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "Could not find onTokenBytes([B)V method");
        return STATUS_CALLBACK_ERROR;
    }

    // 取得 Prompt UTF-8 字串
    const char *prompt_cstr = env->GetStringUTFChars(j_prompt, nullptr);
    if (prompt_cstr == nullptr) {
        return STATUS_TOKENIZE_ERROR;
    }
    const jsize prompt_byte_len = env->GetStringUTFLength(j_prompt);
    std::string prompt_str(prompt_cstr, static_cast<size_t>(prompt_byte_len));
    env->ReleaseStringUTFChars(j_prompt, prompt_cstr);

    // 每次翻譯前清空 KV Cache，確保只依賴明確注入的前文雙語對照，避免上下文污染與記憶體膨脹
    llama_memory_clear(llama_get_memory(handle->ctx), true);

    // Tokenize（parse_special=true 以正確解析 <|im_start|> / <|im_end|>）
    const int32_t required = -llama_tokenize(
        handle->vocab,
        prompt_str.c_str(),
        static_cast<int32_t>(prompt_str.size()),
        nullptr,
        0,
        /*add_special=*/false,
        /*parse_special=*/true
    );
    if (required <= 0) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "Tokenize sizing failed: %d", required);
        return STATUS_TOKENIZE_ERROR;
    }

    std::vector<llama_token> prompt_tokens(static_cast<size_t>(required));
    const int32_t n_prompt = llama_tokenize(
        handle->vocab,
        prompt_str.c_str(),
        static_cast<int32_t>(prompt_str.size()),
        prompt_tokens.data(),
        static_cast<int32_t>(prompt_tokens.size()),
        /*add_special=*/false,
        /*parse_special=*/true
    );
    if (n_prompt <= 0) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "Tokenize failed: %d", n_prompt);
        return STATUS_TOKENIZE_ERROR;
    }

    if (n_prompt >= handle->n_ctx - 8) {
        __android_log_print(
            ANDROID_LOG_ERROR,
            LOG_TAG,
            "Prompt tokens (%d) exceed context limit (%d)",
            n_prompt,
            handle->n_ctx
        );
        return STATUS_CONTEXT_OVERFLOW;
    }

    // 分批 Prefill Prompt（避免單次超過 n_batch）
    for (int32_t offset = 0; offset < n_prompt; offset += handle->n_batch) {
        if (handle->cancel_requested.load(std::memory_order_relaxed)) {
            return STATUS_CANCELLED;
        }
        const int32_t chunk_len = std::min<int32_t>(handle->n_batch, n_prompt - offset);
        llama_batch batch = llama_batch_get_one(prompt_tokens.data() + offset, chunk_len);
        if (llama_decode(handle->ctx, batch) != 0) {
            __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "llama_decode failed during prompt prefill");
            return STATUS_DECODE_ERROR;
        }
    }

    // 建立 Sampler Chain（RAII 確保釋放；依 llama.h 建議先套用 top_k/top_p 再套用 penalties 以提升速度）
    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    sparams.no_perf = true;
    std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
        llama_sampler_chain_init(sparams),
        &llama_sampler_free
    );

    if (temperature <= 0.0f) {
        if (repeat_penalty > 1.0f) {
            llama_sampler_chain_add(
                sampler.get(),
                llama_sampler_init_penalties(
                    llama_vocab_n_tokens(handle->vocab),
                    /*penalty_last_n=*/64,
                    repeat_penalty,
                    0.0f,
                    0.0f
                )
            );
        }
        llama_sampler_chain_add(sampler.get(), llama_sampler_init_greedy());
    } else {
        if (top_k > 0) {
            llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_k(top_k));
        }
        if (top_p > 0.0f && top_p < 1.0f) {
            llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_p(top_p, 1));
        }
        if (repeat_penalty > 1.0f) {
            llama_sampler_chain_add(
                sampler.get(),
                llama_sampler_init_penalties(
                    llama_vocab_n_tokens(handle->vocab),
                    /*penalty_last_n=*/64,
                    repeat_penalty,
                    0.0f,
                    0.0f
                )
            );
        }
        llama_sampler_chain_add(sampler.get(), llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(sampler.get(), llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    // 逐字解碼與串流回調
    const int32_t max_allowed = std::min<int32_t>(
        std::max<int32_t>(1, max_tokens),
        handle->n_ctx - n_prompt - 1
    );

    std::string utf8_pending;
    utf8_pending.reserve(64);

    for (int32_t step = 0; step < max_allowed; ++step) {
        if (handle->cancel_requested.load(std::memory_order_relaxed)) {
            return STATUS_CANCELLED;
        }

        llama_token next_token = llama_sampler_sample(sampler.get(), handle->ctx, -1);

        if (llama_vocab_is_eog(handle->vocab, next_token)) {
            break;
        }

        std::string piece = token_to_piece_bytes(handle->vocab, next_token);
        if (!piece.empty()) {
            utf8_pending.append(piece);
            const size_t valid_len = utf8_complete_prefix_len(utf8_pending);
            if (valid_len > 0) {
                if (!emit_bytes_to_kotlin(env, callback, on_token_bytes_mid, utf8_pending.data(), valid_len)) {
                    return STATUS_CALLBACK_ERROR;
                }
                utf8_pending.erase(0, valid_len);
            }
        }

        llama_batch next_batch = llama_batch_get_one(&next_token, 1);
        if (llama_decode(handle->ctx, next_batch) != 0) {
            __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "llama_decode failed at step %d", step);
            return STATUS_DECODE_ERROR;
        }
    }

    // 若迴圈結束時仍有殘餘位元組，一併輸出
    if (!utf8_pending.empty() && !handle->cancel_requested.load(std::memory_order_relaxed)) {
        if (!emit_bytes_to_kotlin(env, callback, on_token_bytes_mid, utf8_pending.data(), utf8_pending.size())) {
            return STATUS_CALLBACK_ERROR;
        }
    }

    return handle->cancel_requested.load(std::memory_order_relaxed) ? STATUS_CANCELLED : STATUS_OK;
}

/**
 * 非阻塞通知中斷當前正在進行的翻譯推論（可從 UI 執行緒安全呼叫）
 */
JNIEXPORT void JNICALL
Java_com_bilingual_subtitle_llm_LlamaTranslator_nativeCancelGeneration(
    JNIEnv * /*env*/,
    jobject /*thiz*/,
    jlong handle_ptr
) {
    if (handle_ptr == 0) {
        return;
    }
    auto *handle = reinterpret_cast<LlamaHandle *>(handle_ptr);
    handle->cancel_requested.store(true, std::memory_order_relaxed);
}

/**
 * 釋放 llama_context 與 llama_model 記憶體
 */
JNIEXPORT void JNICALL
Java_com_bilingual_subtitle_llm_LlamaTranslator_nativeReleaseModel(
    JNIEnv * /*env*/,
    jobject /*thiz*/,
    jlong handle_ptr
) {
    if (handle_ptr == 0) {
        return;
    }
    auto *handle = reinterpret_cast<LlamaHandle *>(handle_ptr);
    handle->cancel_requested.store(true, std::memory_order_relaxed);

    {
        std::lock_guard<std::mutex> lock(handle->infer_mutex);
        if (handle->ctx != nullptr) {
            llama_free(handle->ctx);
            handle->ctx = nullptr;
        }
        if (handle->model != nullptr) {
            llama_model_free(handle->model);
            handle->model = nullptr;
        }
        handle->vocab = nullptr;
    }

    delete handle;
    __android_log_print(ANDROID_LOG_INFO, LOG_TAG, "LlamaHandle released");
}

} // extern "C"
