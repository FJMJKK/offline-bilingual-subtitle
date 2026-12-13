#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LlamaStreamStatus) {
    LlamaStreamStatusOK = 0,
    LlamaStreamStatusCancelled = 1,
    LlamaStreamStatusInvalidHandle = -1,
    LlamaStreamStatusTokenizeError = -2,
    LlamaStreamStatusContextOverflow = -3,
    LlamaStreamStatusDecodeError = -4
};

/// Objective-C++ bridge wrapping llama.cpp with Apple Metal GPU acceleration and UTF-8 safe streaming.
@interface LlamaBridge : NSObject

@property (nonatomic, readonly) BOOL isLoaded;

/// Loads a local GGUF model. Set nGpuLayers = 99 to offload all layers onto Apple Metal GPU.
- (BOOL)loadModelAtPath:(NSString *)modelPath
            contextSize:(int32_t)contextSize
              batchSize:(int32_t)batchSize
                threads:(int32_t)threads
             nGpuLayers:(int32_t)nGpuLayers
                  error:(NSError * _Nullable * _Nullable)error;

/// Runs a single streaming translation synchronously on the caller's serial queue.
/// Emits complete UTF-8 string chunks via onToken.
- (LlamaStreamStatus)generateStreamWithPrompt:(NSString *)prompt
                                    maxTokens:(int32_t)maxTokens
                                  temperature:(float)temperature
                                         topP:(float)topP
                                         topK:(int32_t)topK
                                repeatPenalty:(float)repeatPenalty
                                      onToken:(void (^)(NSString *piece))onToken;

/// Non-blocking atomic cancellation safe to invoke from any thread (including main thread).
- (void)cancelCurrentGeneration;

/// Releases llama_context and llama_model memory.
- (void)releaseModel;

@end

NS_ASSUME_NONNULL_END
