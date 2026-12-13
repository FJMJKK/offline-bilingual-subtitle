#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SherpaDecodedResult : NSObject
@property (nonatomic, copy, readonly) NSString *text;
@property (nonatomic, copy, readonly) NSString *lang;
- (instancetype)initWithText:(NSString *)text lang:(NSString *)lang;
@end

/// Objective-C++ bridge wrapping Sherpa-ONNX C API (Silero VAD + Moonshine-Medium-EN / SenseVoice-Small).
@interface SherpaBridge : NSObject

@property (nonatomic, readonly) BOOL isReady;

- (BOOL)configureVadWithModelPath:(NSString *)sileroVadPath
                        threshold:(float)threshold
               minSilenceDuration:(float)minSilenceDuration
                minSpeechDuration:(float)minSpeechDuration
                maxSpeechDuration:(float)maxSpeechDuration
                            error:(NSError * _Nullable * _Nullable)error;

- (BOOL)configureMoonshineWithPreprocessor:(NSString *)preprocessorPath
                                   encoder:(NSString *)encoderPath
                           uncachedDecoder:(NSString *)uncachedDecoderPath
                             cachedDecoder:(NSString *)cachedDecoderPath
                                    tokens:(NSString *)tokensPath
                                   threads:(int32_t)threads
                                     error:(NSError * _Nullable * _Nullable)error;

- (BOOL)configureSenseVoiceWithModel:(NSString *)modelPath
                              tokens:(NSString *)tokensPath
                            language:(NSString *)language
                             threads:(int32_t)threads
                               error:(NSError * _Nullable * _Nullable)error;

- (void)vadAcceptWaveform:(const float *)samples count:(int32_t)count;
- (BOOL)vadIsSpeechDetected;
- (BOOL)vadIsEmpty;
- (nullable NSData *)vadPopSegmentFloatData;
- (void)vadFlush;
- (void)vadReset;

- (nullable SherpaDecodedResult *)decodeFloatSamples:(const float *)samples
                                               count:(int32_t)count
                                          sampleRate:(int32_t)sampleRate;

- (void)releaseRecognizer;
- (void)releaseAll;

@end

NS_ASSUME_NONNULL_END
