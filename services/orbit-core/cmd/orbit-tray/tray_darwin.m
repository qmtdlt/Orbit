//go:build darwin && cgo

#import <AppKit/AppKit.h>
#import <ServiceManagement/ServiceManagement.h>
#import "_cgo_export.h"

static NSString *statusLine(void) {
    char *message = trayStatus();
    NSString *line = [NSString stringWithUTF8String:message];
    free(message);
    return line;
}

static void alert(NSString *message) {
    NSAlert *dialog = [[NSAlert alloc] init];
    dialog.messageText = @"Orbit Core";
    dialog.informativeText = message;
    [dialog runModal];
    [dialog release];
}

@interface OrbitTray : NSObject <NSApplicationDelegate>
@end

@implementation OrbitTray
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSStatusItem *item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
    [item retain];
    NSStatusBarButton *button = item.button;
    NSImage *image = [[NSApp applicationIconImage] copy];
    image.size = NSMakeSize(18, 18);
    button.image = image;
    [image release];
    button.toolTip = @"Orbit Core";
    button.target = self;
    button.action = @selector(clicked:);
    [button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    trayStart();
    [NSTimer scheduledTimerWithTimeInterval:0.2 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    trayOpen();
    return NO;
}
- (void)tick:(NSTimer *)timer {
    int action = trayTick();
    if (action > 0) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"http://127.0.0.1:47822/"]];
    } else if (action < 0) alert(statusLine());
}
- (void)clicked:(NSStatusBarButton *)button {
    NSEvent *event = NSApp.currentEvent;
    if (event.type != NSEventTypeRightMouseUp && !(event.modifierFlags & NSEventModifierFlagControl)) {
        trayOpen();
        return;
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Orbit Core"] autorelease];
    [menu addItemWithTitle:statusLine() action:nil keyEquivalent:@""];
    [menu addItem:[NSMenuItem separatorItem]];
    NSArray *labels = @[@"打开管理页面", @"登录时自动启动", @"重启服务", @"退出 Orbit Core"];
    for (NSInteger i=0; i<4; i++) {
        if (i==3) [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *entry = [menu addItemWithTitle:labels[i] action:@selector(selectItem:) keyEquivalent:@""];
        entry.target = self;
        entry.tag = i;
        if (i==1) {
            SMAppServiceStatus state = SMAppService.mainAppService.status;
            entry.state = state == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
            if (state == SMAppServiceStatusRequiresApproval) entry.title = @"在系统设置中允许登录启动…";
        }
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMinY(button.bounds)) inView:button];
}
- (void)selectItem:(NSMenuItem *)sender {
    switch (sender.tag) {
        case 0: trayOpen(); break;
        case 1: {
            SMAppService *service = SMAppService.mainAppService;
            NSError *error = nil;
            if (service.status == SMAppServiceStatusEnabled) [service unregisterAndReturnError:&error];
            else if (service.status != SMAppServiceStatusRequiresApproval) [service registerAndReturnError:&error];
            if (error) alert(error.localizedDescription);
            else if (service.status == SMAppServiceStatusRequiresApproval) [SMAppService openSystemSettingsLoginItems];
            break;
        }
        case 2: trayRestart(); break;
        case 3: [NSApp terminate:nil]; break;
    }
}
- (void)applicationWillTerminate:(NSNotification *)notification { trayStop(); }
@end

void runTray(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        OrbitTray *delegate = [[OrbitTray alloc] init];
        NSApp.delegate = delegate;
        [NSApp run];
        [delegate release];
    }
}
