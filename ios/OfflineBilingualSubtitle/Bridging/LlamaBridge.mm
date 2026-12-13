#import "LlamaBridge.h"

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "llama.h"

namespace {

std::once_flag g_llama_backend_once;

void ios_llama_log_callback(ggml_log_level level, const char *text, void * /*user_data*/) {
    if (text == nullptr) return;
    if (level == GGML_LOG_LEVEL_ERROR || level == GGML_LOG_LEVEL_WARN) {
        NSLog(@"[LlamaBridge] %s", text);
    }
}

void ensure_llama_backend_initialized() {
    std::call_once(g_llama_backend_once, []() {
        llama_log_set(ios_llama_log_callback, nullptr);
        llama_backend_init();
    });
}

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

std::string token_to_piece_bytes(const llama_vocab *vocab, llama_token token) {
    char stack_buf[256];
    int32_t n = llama_token_to_piece(vocab, token, stack_buf, sizeof(stack_buf), 0, /*special=*/false);
    if (n >= 0) {
        return std::string(stack_buf, static_cast<size_t>(n));
    }
    const int32_t needed = -n;
    std::vector<char> heap_buf(static_cast<size_t>(needed));
    n = llama_token_to_piece(vocab, token, heap_buf.data(), needed, 0, /*special=*/false);
    if (n <= 0) {
        return {};
    }
    return std::string(heap_buf.data(), static_cast<size_t>(n));
}

} // namespace

@implementation LlamaBridge {
    llama_model *_model;
    llama_context *_ctx;
    const llama_vocab *_vocab;
    int32_t _nCtx;
    int32_t _nBatch;
    std::atomic<bool> _cancelRequested;
    std::mutex _inferMutex;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _model = nullptr;
        _ctx = nullptr;
        _vocab = nullptr;
        _nCtx = 1024;
        _nBatch = 256;
        _cancelRequested.store(false);
    }
    return self;
}

- (void)dealloc {
    [self releaseModel];
}

- (BOOL)isLoaded {
    return _model != nullptr && _ctx != nullptr && _vocab != nullptr;
}

- (BOOL)loadModelAtPath:(NSString *)modelPath
            contextSize:(int32_t)contextSize
              batchSize:(int32_t)batchSize
                threads:(int32_t)threads
             nGpuLayers:(int32_t)nGpuLayers
                  error:(NSError * _Nullable * _Nullable)error {
    ensure_llama_backend_initialized();

    _cancelRequested.store(true, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(_inferMutex);
    [self releaseModelLocked];

    const char *pathCstr = [modelPath fileSystemRepresentation];
    if (pathCstr == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:@"LlamaBridge"
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"模型路徑無效"}];
        }
        return NO;
    }

    const int32_t safeCtx = std::max<int32_t>(512, contextSize);
    const int32_t safeBatch = std::min<int32_t>(safeCtx, std::max<int32_t>(128, batchSize));
    const int32_t safeThreads = std::max<int32_t>(1, threads);

    llama_model_params modelParams = llama_model_default_params();
    modelParams.n_gpu_layers = nGpuLayers; // 99 -> Apple Metal GPU 全層卸載加速

    llama_model *loadedModel = llama_model_load_from_file(pathCstr, modelParams);
    if (loadedModel == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:@"LlamaBridge"
                                         code:-2
                                     userInfo:@{NSLocalizedDescriptionKey: @"llama.cpp 載入 GGUF 模型失敗（請確認檔案完整且記憶體足夠）"}];
        }
        return NO;
    }

    llama_context_params ctxParams = llama_context_default_params();
    ctxParams.n_ctx = static_cast<uint32_t>(safeCtx);
    ctxParams.n_batch = static_cast<uint32_t>(safeBatch);
    ctxParams.n_ubatch = static_cast<uint32_t>(safeBatch);
    ctxParams.n_threads = safeThreads;
    ctxParams.n_threads_batch = safeThreads;
    ctxParams.no_perf = true;

    llama_context *createdCtx = llama_init_from_model(loadedModel, ctxParams);
    if (createdCtx == nullptr) {
        llama_model_free(loadedModel);
        if (error) {
            *error = [NSError errorWithDomain:@"LlamaBridge"
                                         code:-3
                                     userInfo:@{NSLocalizedDescriptionKey: @"無法建立 llama_context（可能記憶體不足）"}];
        }
        return NO;
    }

    _model = loadedModel;
    _ctx = createdCtx;
    _vocab = llama_model_get_vocab(loadedModel);
    _nCtx = safeCtx;
    _nBatch = safeBatch;
    _cancelRequested.store(false, std::memory_order_relaxed);
    return YES;
}

- (LlamaStreamStatus)generateStreamWithPrompt:(NSString *)prompt
                                    maxTokens:(int32_t)maxTokens
                                  temperature:(float)temperature
                                         topP:(float)topP
                                         topK:(int32_t)topK
                                repeatPenalty:(float)repeatPenalty
                                      onToken:(void (^)(NSString *piece))onToken {
    std::lock_guard<std::mutex> lock(_inferMutex);
    if (_model == nullptr || _ctx == nullptr || _vocab == nullptr) {
        return LlamaStreamStatusInvalidHandle;
    }

    _cancelRequested.store(false, std::memory_order_relaxed);

    const char *promptCstr = [prompt UTF8String];
    if (promptCstr == nullptr) {
        return LlamaStreamStatusTokenizeError;
    }
    std::string promptStr(promptCstr);

    // 每次翻譯前清空 KV Cache，保持單句 + 前 1~2 句上下文零汙染
    llama_memory_clear(llama_get_memory(_ctx), true);

    const int32_t required = -llama_tokenize(
        _vocab,
        promptStr.c_str(),
        static_cast<int32_t>(promptStr.size()),
        nullptr,
        0,
        /*add_special=*/false,
        /*parse_special=*/true
    );
    if (required <= 0) {
        return LlamaStreamStatusTokenizeError;
    }

    std::vector<llama_token> promptTokens(static_cast<size_t>(required));
    const int32_t nPrompt = llama_tokenize(
        _vocab,
        promptStr.c_str(),
        static_cast<int32_t>(promptStr.size()),
        promptTokens.data(),
        static_cast<int32_t>(promptTokens.size()),
        /*add_special=*/false,
        /*parse_special=*/true
    );
    if (nPrompt <= 0) {
        return LlamaStreamStatusTokenizeError;
    }
    if (nPrompt >= _nCtx - 8) {
        return LlamaStreamStatusContextOverflow;
    }

    // 分批 Prefill
    for (int32_t offset = 0; offset < nPrompt; offset += _nBatch) {
        if (_cancelRequested.load(std::memory_order_relaxed)) {
            return LlamaStreamStatusCancelled;
        }
        const int32_t chunkLen = std::min<int32_t>(_nBatch, nPrompt - offset);
        llama_batch batch = llama_batch_get_one(promptTokens.data() + offset, chunkLen);
        if (llama_decode(_ctx, batch) != 0) {
            return LlamaStreamStatusDecodeError;
        }
    }

    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    sparams.no_perf = true;
    std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
        llama_sampler_chain_init(sparams),
        &llama_sampler_free
    );

    if (temperature <= 0.0f) {
        if (repeatPenalty > 1.0f) {
            llama_sampler_chain_add(
                sampler.get(),
                llama_sampler_init_penalties(llama_vocab_n_tokens(_vocab), 64, repeatPenalty, 0.0f, 0.0f)
            );
        }
        llama_sampler_chain_add(sampler.get(), llama_sampler_init_greedy());
    } else {
        if (topK > 0) {
            llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_k(topK));
        }
        if (topP > 0.0f && topP < 1.0f) {
            llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_p(topP, 1));
        }
        if (repeatPenalty > 1.0f) {
            llama_sampler_chain_add(
                sampler.get(),
                llama_sampler_init_penalties(llama_vocab_n_tokens(_vocab), 64, repeatPenalty, 0.0f, 0.0f)
            );
        }
        llama_sampler_chain_add(sampler.get(), llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(sampler.get(), llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    const int32_t maxAllowed = std::min<int32_t>(std::max<int32_t>(1, maxTokens), _nCtx - nPrompt - 1);
    std::string utf8Pending;
    utf8Pending.reserve(64);

    for (int32_t step = 0; step < maxAllowed; ++step) {
        if (_cancelRequested.load(std::memory_order_relaxed)) {
            return LlamaStreamStatusCancelled;
        }

        llama_token nextToken = llama_sampler_sample(sampler.get(), _ctx, -1);
        if (llama_vocab_is_eog(_vocab, nextToken)) {
            break;
        }

        std::string piece = token_to_piece_bytes(_vocab, nextToken);
        if (!piece.empty()) {
            utf8Pending.append(piece);
            const size_t validLen = utf8_complete_prefix_len(utf8Pending);
            if (validLen > 0) {
                @autoreleasepool {
                    NSString *str = [[NSString alloc] initWithBytes:utf8Pending.data()
                                                             length:validLen
                                                           encoding:NSUTF8StringEncoding];
                    if (str.length > 0 && onToken) {
                        onToken(str);
                    }
                }
                utf8Pending.erase(0, validLen);
            }
        }

        llama_batch nextBatch = llama_batch_get_one(&nextToken, 1);
        if (llama_decode(_ctx, nextBatch) != 0) {
            return LlamaStreamStatusDecodeError;
        }
    }

    if (!utf8Pending.empty() && !_cancelRequested.load(std::memory_order_relaxed)) {
        @autoreleasepool {
            NSString *tail = [[NSString alloc] initWithBytes:utf8Pending.data()
                                                      length:utf8Pending.size()
                                                    encoding:NSUTF8StringEncoding];
            if (tail.length > 0 && onToken) {
                onToken(tail);
            }
        }
    }

    return _cancelRequested.load(std::memory_order_relaxed) ? LlamaStreamStatusCancelled : LlamaStreamStatusOK;
}

- (void)cancelCurrentGeneration {
    _cancelRequested.store(true, std::memory_order_relaxed);
}

- (void)releaseModel {
    _cancelRequested.store(true, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(_inferMutex);
    [self releaseModelLocked];
}

- (void)releaseModelLocked {
    if (_ctx != nullptr) {
        llama_free(_ctx);
        _ctx = nullptr;
    }
    if (_model != nullptr) {
        llama_model_free(_model);
        _model = nullptr;
    }
    _vocab = nullptr;
}

@end
