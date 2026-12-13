#import "SherpaBridge.h"

#include <cstring>
#include <string>

#include "sherpa-onnx/c-api/c-api.h"

@implementation SherpaDecodedResult

- (instancetype)initWithText:(NSString *)text lang:(NSString *)lang {
    self = [super init];
    if (self) {
        _text = [text copy];
        _lang = [lang copy];
    }
    return self;
}

@end

@implementation SherpaBridge {
    const SherpaOnnxVoiceActivityDetector *_vad;
    const SherpaOnnxOfflineRecognizer *_recognizer;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _vad = nullptr;
        _recognizer = nullptr;
    }
    return self;
}

- (void)dealloc {
    [self releaseAll];
}

- (BOOL)isReady {
    return _vad != nullptr && _recognizer != nullptr;
}

- (BOOL)configureVadWithModelPath:(NSString *)sileroVadPath
                        threshold:(float)threshold
               minSilenceDuration:(float)minSilenceDuration
                minSpeechDuration:(float)minSpeechDuration
                maxSpeechDuration:(float)maxSpeechDuration
                            error:(NSError * _Nullable * _Nullable)error {
    if (_vad != nullptr) {
        SherpaOnnxVoiceActivityDetectorReset(_vad);
        return YES;
    }

    std::string modelPathStr([sileroVadPath fileSystemRepresentation]);
    std::string providerStr("cpu");

    SherpaOnnxVadModelConfig cfg;
    std::memset(&cfg, 0, sizeof(cfg));
    cfg.silero_vad.model = modelPathStr.c_str();
    cfg.silero_vad.threshold = threshold;
    cfg.silero_vad.min_silence_duration = minSilenceDuration;
    cfg.silero_vad.min_speech_duration = minSpeechDuration;
    cfg.silero_vad.window_size = 512;
    cfg.silero_vad.max_speech_duration = maxSpeechDuration;
    cfg.sample_rate = 16000;
    cfg.num_threads = 1;
    cfg.provider = providerStr.c_str();
    cfg.debug = 0;

    _vad = SherpaOnnxCreateVoiceActivityDetector(&cfg, 30.0f);
    if (_vad == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:@"SherpaBridge"
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"初始化 Silero VAD 失敗"}];
        }
        return NO;
    }
    return YES;
}

- (BOOL)configureMoonshineWithPreprocessor:(NSString *)preprocessorPath
                                   encoder:(NSString *)encoderPath
                           uncachedDecoder:(NSString *)uncachedDecoderPath
                             cachedDecoder:(NSString *)cachedDecoderPath
                                    tokens:(NSString *)tokensPath
                                   threads:(int32_t)threads
                                     error:(NSError * _Nullable * _Nullable)error {
    [self releaseRecognizer];

    std::string preStr([preprocessorPath fileSystemRepresentation]);
    std::string encStr([encoderPath fileSystemRepresentation]);
    std::string uncStr([uncachedDecoderPath fileSystemRepresentation]);
    std::string cacStr([cachedDecoderPath fileSystemRepresentation]);
    std::string tokStr([tokensPath fileSystemRepresentation]);
    std::string providerStr("cpu");
    std::string decodingStr("greedy_search");

    SherpaOnnxOfflineRecognizerConfig cfg;
    std::memset(&cfg, 0, sizeof(cfg));
    cfg.feat_config.sample_rate = 16000;
    cfg.feat_config.feature_dim = 80;
    cfg.model_config.moonshine.preprocessor = preStr.c_str();
    cfg.model_config.moonshine.encoder = encStr.c_str();
    cfg.model_config.moonshine.uncached_decoder = uncStr.c_str();
    cfg.model_config.moonshine.cached_decoder = cacStr.c_str();
    cfg.model_config.tokens = tokStr.c_str();
    cfg.model_config.num_threads = threads;
    cfg.model_config.debug = 0;
    cfg.model_config.provider = providerStr.c_str();
    cfg.decoding_method = decodingStr.c_str();

    _recognizer = SherpaOnnxCreateOfflineRecognizer(&cfg);
    if (_recognizer == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:@"SherpaBridge"
                                         code:-2
                                     userInfo:@{NSLocalizedDescriptionKey: @"初始化 Moonshine-Medium-EN 失敗"}];
        }
        return NO;
    }
    return YES;
}

- (BOOL)configureSenseVoiceWithModel:(NSString *)modelPath
                              tokens:(NSString *)tokensPath
                            language:(NSString *)language
                             threads:(int32_t)threads
                               error:(NSError * _Nullable * _Nullable)error {
    [self releaseRecognizer];

    std::string modStr([modelPath fileSystemRepresentation]);
    std::string tokStr([tokensPath fileSystemRepresentation]);
    std::string langStr([language UTF8String] ?: "auto");
    std::string providerStr("cpu");
    std::string decodingStr("greedy_search");

    SherpaOnnxOfflineRecognizerConfig cfg;
    std::memset(&cfg, 0, sizeof(cfg));
    cfg.feat_config.sample_rate = 16000;
    cfg.feat_config.feature_dim = 80;
    cfg.model_config.sense_voice.model = modStr.c_str();
    cfg.model_config.sense_voice.language = langStr.c_str();
    cfg.model_config.sense_voice.use_itn = 1;
    cfg.model_config.tokens = tokStr.c_str();
    cfg.model_config.num_threads = threads;
    cfg.model_config.debug = 0;
    cfg.model_config.provider = providerStr.c_str();
    cfg.decoding_method = decodingStr.c_str();

    _recognizer = SherpaOnnxCreateOfflineRecognizer(&cfg);
    if (_recognizer == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:@"SherpaBridge"
                                         code:-3
                                     userInfo:@{NSLocalizedDescriptionKey: @"初始化 SenseVoice-Small 失敗"}];
        }
        return NO;
    }
    return YES;
}

- (void)vadAcceptWaveform:(const float *)samples count:(int32_t)count {
    if (_vad == nullptr || samples == nullptr || count <= 0) return;
    SherpaOnnxVoiceActivityDetectorAcceptWaveform(_vad, samples, count);
}

- (BOOL)vadIsSpeechDetected {
    if (_vad == nullptr) return NO;
    return SherpaOnnxVoiceActivityDetectorDetected(_vad) != 0;
}

- (BOOL)vadIsEmpty {
    if (_vad == nullptr) return YES;
    return SherpaOnnxVoiceActivityDetectorEmpty(_vad) != 0;
}

- (nullable NSData *)vadPopSegmentFloatData {
    if (_vad == nullptr || SherpaOnnxVoiceActivityDetectorEmpty(_vad) != 0) {
        return nil;
    }
    const SherpaOnnxSpeechSegment *seg = SherpaOnnxVoiceActivityDetectorFront(_vad);
    SherpaOnnxVoiceActivityDetectorPop(_vad);
    if (seg == nullptr) {
        return nil;
    }
    NSData *data = nil;
    if (seg->samples != nullptr && seg->n > 0) {
        data = [NSData dataWithBytes:seg->samples length:static_cast<NSUInteger>(seg->n) * sizeof(float)];
    }
    SherpaOnnxDestroySpeechSegment(seg);
    return data;
}

- (void)vadFlush {
    if (_vad != nullptr) {
        SherpaOnnxVoiceActivityDetectorFlush(_vad);
    }
}

- (void)vadReset {
    if (_vad != nullptr) {
        SherpaOnnxVoiceActivityDetectorReset(_vad);
    }
}

- (nullable SherpaDecodedResult *)decodeFloatSamples:(const float *)samples
                                               count:(int32_t)count
                                          sampleRate:(int32_t)sampleRate {
    if (_recognizer == nullptr || samples == nullptr || count <= 0) {
        return nil;
    }
    const SherpaOnnxOfflineStream *stream = SherpaOnnxCreateOfflineStream(_recognizer);
    if (stream == nullptr) {
        return nil;
    }

    SherpaOnnxAcceptWaveformOffline(stream, sampleRate, samples, count);
    SherpaOnnxDecodeOfflineStream(_recognizer, stream);
    const SherpaOnnxOfflineRecognizerResult *res = SherpaOnnxGetOfflineStreamResult(stream);

    SherpaDecodedResult *output = nil;
    if (res != nullptr) {
        NSString *text = res->text != nullptr ? [NSString stringWithUTF8String:res->text] : @"";
        NSString *lang = res->lang != nullptr ? [NSString stringWithUTF8String:res->lang] : @"";
        output = [[SherpaDecodedResult alloc] initWithText:text ?: @"" lang:lang ?: @""];
        SherpaOnnxDestroyOfflineRecognizerResult(res);
    }

    SherpaOnnxDestroyOfflineStream(stream);
    return output;
}

- (void)releaseRecognizer {
    if (_recognizer != nullptr) {
        SherpaOnnxDestroyOfflineRecognizer(_recognizer);
        _recognizer = nullptr;
    }
}

- (void)releaseAll {
    [self releaseRecognizer];
    if (_vad != nullptr) {
        SherpaOnnxDestroyVoiceActivityDetector(_vad);
        _vad = nullptr;
    }
}

@end
