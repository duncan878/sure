#import <Foundation/Foundation.h>
#import <Vision/Vision.h>

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc != 2) return 2;

    NSURL *imageURL = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
    VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
    request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    request.usesLanguageCorrection = YES;

    NSError *error = nil;
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithURL:imageURL options:@{}];
    if (![handler performRequests:@[request] error:&error]) {
      fprintf(stderr, "Vision recognition failed: %s\n", error.localizedDescription.UTF8String);
      return 1;
    }

    for (VNRecognizedTextObservation *observation in request.results) {
      VNRecognizedText *text = [[observation topCandidates:1] firstObject];
      if (text) printf("%s\n", text.string.UTF8String);
    }
  }
  return 0;
}
