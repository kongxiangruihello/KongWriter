#import <Cocoa/Cocoa.h>
#import <Sparkle/Sparkle.h>

@interface InlineUpdateHarness : NSObject <NSApplicationDelegate, SPUUserDriver>
@property (nonatomic, strong) SPUUpdater *updater;
@property (nonatomic, copy) NSString *receipt;
@end

@implementation InlineUpdateHarness
- (void)record:(NSString *)line {
    fprintf(stderr, "%s\n", line.UTF8String);
    if (self.receipt) {
        [line writeToFile:self.receipt atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.receipt = [NSBundle.mainBundle objectForInfoDictionaryKey:@"KongWriterHarnessReceipt"];
    self.updater = [[SPUUpdater alloc] initWithHostBundle:NSBundle.mainBundle
                                       applicationBundle:NSBundle.mainBundle userDriver:self delegate:nil];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) {
        [self record:[@"startup-error: " stringByAppendingString:error.localizedDescription]];
        [NSApp terminate:nil];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self.updater checkForUpdates]; });
}

- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply {
    reply([[SUUpdatePermissionResponse alloc] initWithAutomaticUpdateChecks:NO sendSystemProfile:NO]);
}
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation { NSLog(@"checking"); }
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    NSLog(@"found %@", item.versionString);
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {}
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    [self record:[@"not-found: " stringByAppendingString:error.localizedDescription]];
    acknowledgement();
    [NSApp terminate:nil];
}
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    [self record:[@"rejected: " stringByAppendingString:error.localizedDescription]];
    acknowledgement();
    [NSApp terminate:nil];
}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation { NSLog(@"downloading"); }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { NSLog(@"extracting"); }
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply {
    [self record:@"install-requested"];
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))acknowledgement { acknowledgement(); }
- (void)dismissUpdateInstallation {}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *application = NSApplication.sharedApplication;
        InlineUpdateHarness *harness = [InlineUpdateHarness new];
        application.delegate = harness;
        [application run];
    }
    return 0;
}
