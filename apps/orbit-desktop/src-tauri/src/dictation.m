#import <Foundation/Foundation.h>
#import <Speech/Speech.h>

// Called on a blocking worker. Speech can deliver callbacks on the main queue.
int orbit_recognize(const char *path, char *output, size_t capacity) {
    @autoreleasepool {
        if ([SFSpeechRecognizer authorizationStatus] == SFSpeechRecognizerAuthorizationStatusNotDetermined) {
            dispatch_semaphore_t permission = dispatch_semaphore_create(0);
            [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status) {
                (void)status;
                dispatch_semaphore_signal(permission);
            }];
            if (dispatch_semaphore_wait(permission, dispatch_time(DISPATCH_TIME_NOW, 90LL * NSEC_PER_SEC))) return 1;
        }
        if ([SFSpeechRecognizer authorizationStatus] != SFSpeechRecognizerAuthorizationStatusAuthorized) return 1;
        NSLocale *locale = [NSLocale localeWithLocaleIdentifier:@"zh-CN"];
        SFSpeechRecognizer *engine = [[SFSpeechRecognizer alloc] initWithLocale:locale];
        if (!engine.isAvailable || !engine.supportsOnDeviceRecognition) return 2;
        NSURL *file = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
        SFSpeechURLRecognitionRequest *request = [[SFSpeechURLRecognitionRequest alloc] initWithURL:file];
        request.requiresOnDeviceRecognition = YES;
        request.shouldReportPartialResults = NO;
        request.contextualStrings = @[@"Orbit", @"Codex", @"Antigravity", @"Tailscale", @"GitHub", @"OpenAI"];
        dispatch_semaphore_t ready = dispatch_semaphore_create(0);
        __block NSString *text = nil;
        SFSpeechRecognitionTask *task = [engine recognitionTaskWithRequest:request resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
            if (result.isFinal || error) {
                @synchronized (request) {
                    if (result.isFinal) text = [result.bestTranscription.formattedString copy];
                }
                dispatch_semaphore_signal(ready);
            }
        }];
        long timeout = dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 75LL * NSEC_PER_SEC));
        [task cancel];
        if (timeout) return 3;
        @synchronized (request) {
            return text.length && [text getCString:output maxLength:capacity encoding:NSUTF8StringEncoding] ? 0 : 4;
        }
    }
}
