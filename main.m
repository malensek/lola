// lola: run apps fast

#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>

static const CGFloat kWidth = 512, kFieldH = 56, kRowH = 40, kPad = 6;
static const NSUInteger kMaxRows = 5;

#pragma mark - Index

@interface App : NSObject
@property (copy) NSString *name, *path;
@end

@implementation App
+ (instancetype)appWithPath:(NSString *)path {
    App *a = [App new];
    a.path = path;
    a.name = path.lastPathComponent.stringByDeletingPathExtension;
    return a;
}
@end

static NSArray<NSString *> *searchRoots(void) {
    return @[@"/Applications", @"/System/Applications",
             [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"],
             @"/System/Library/CoreServices/Applications"];
}

static NSArray<App *> *discoverApps(void) {
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    void (^add)(NSString *) = ^(NSString *p) {
        if ([seen containsObject:p]) return;
        [seen addObject:p];
        [apps addObject:[App appWithPath:p]];
    };
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *root in searchRoots()) {
        NSDirectoryEnumerator *e = [fm enumeratorAtURL:[NSURL fileURLWithPath:root]
                            includingPropertiesForKeys:nil
                                               options:NSDirectoryEnumerationSkipsPackageDescendants |
                                                       NSDirectoryEnumerationSkipsHiddenFiles
                                          errorHandler:nil];
        for (NSURL *u in e) {
            if ([u.pathExtension isEqualToString:@"app"]) add(u.path);
            else if (e.level >= 3) [e skipDescendants];
        }
    }
    add(@"/System/Library/CoreServices/Finder.app");
    return apps;
}

// Case-insensitive substring match, alphabetical.
static NSArray<App *> *rank(NSString *query, NSArray<App *> *apps) {
    query = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!query.length) return @[];

    NSMutableArray<App *> *hits = [NSMutableArray array];
    for (App *a in apps)
        if ([a.name rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)
            [hits addObject:a];
    [hits sortUsingComparator:^NSComparisonResult(App *x, App *y) {
        return [x.name localizedCaseInsensitiveCompare:y.name];
    }];
    return [hits subarrayWithRange:NSMakeRange(0, MIN(hits.count, kMaxRows))];
}

#pragma mark - UI

@interface Panel : NSPanel
@end

@implementation Panel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface ResultsView : NSView
@property NSArray<App *> *results;
@property NSInteger selected;
@property (copy) void (^onClick)(NSInteger row);
@end

@implementation ResultsView
- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirty {
    NSFont *font = [NSFont systemFontOfSize:15];
    NSDictionary *normal = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.labelColor};
    NSDictionary *hilite = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.alternateSelectedControlTextColor};
    for (NSInteger i = 0; i < (NSInteger)self.results.count; i++) {
        App *a = self.results[i];
        NSRect row = NSMakeRect(kPad, i * kRowH, self.bounds.size.width - 2 * kPad, kRowH);
        BOOL sel = i == self.selected;
        if (sel) {
            [NSColor.selectedContentBackgroundColor setFill];
            [[NSBezierPath bezierPathWithRoundedRect:row xRadius:10 yRadius:10] fill];
        }
        NSDictionary *attrs = sel ? hilite : normal;
        CGFloat h = [a.name sizeWithAttributes:attrs].height;
        [a.name drawAtPoint:NSMakePoint(NSMinX(row) + 12, NSMidY(row) - h / 2) withAttributes:attrs];
    }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    NSInteger row = (NSInteger)(p.y / kRowH);
    if (row >= 0 && row < (NSInteger)self.results.count && self.onClick) self.onClick(row);
}
@end

#pragma mark - Launcher

@interface Launcher : NSObject <NSApplicationDelegate, NSTextFieldDelegate, NSWindowDelegate>
- (void)toggle;
@end

static OSStatus hotKeyHandler(EventHandlerCallRef next, EventRef e, void *ctx) {
    [(__bridge Launcher *)ctx toggle];
    return noErr;
}

@implementation Launcher {
    Panel *panel;
    NSTextField *field;
    NSBox *separator;
    ResultsView *list;
    NSArray<App *> *apps;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    apps = discoverApps();
    [self buildUI];
    [self registerHotKey];
}

- (void)buildUI {
    panel = [[Panel alloc] initWithContentRect:NSMakeRect(0, 0, kWidth, kFieldH)
                                     styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                       backing:NSBackingStoreBuffered defer:NO];
    panel.level = NSStatusWindowLevel;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.delegate = self;

    NSVisualEffectView *fx = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, kWidth, kFieldH)];
    fx.material = NSVisualEffectMaterialHUDWindow;
    fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    fx.state = NSVisualEffectStateActive;
    panel.contentView = fx;

    field = [NSTextField new];
    field.font = [NSFont systemFontOfSize:24 weight:NSFontWeightLight];
    field.bezeled = NO;
    field.bordered = NO;
    field.drawsBackground = NO;
    field.focusRingType = NSFocusRingTypeNone;
    field.cell.scrollable = YES;
    field.cell.usesSingleLineMode = YES;
    field.delegate = self;

    separator = [NSBox new];
    separator.boxType = NSBoxSeparator;

    list = [ResultsView new];
    __weak Launcher *weak = self;
    list.onClick = ^(NSInteger row) { [weak launch:row]; };

    [panel.contentView addSubview:field];
    [panel.contentView addSubview:separator];
    [panel.contentView addSubview:list];
}

- (void)registerHotKey {
    EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
    OSStatus status = InstallApplicationEventHandler(&hotKeyHandler, 1, &spec, (__bridge void *)self, NULL);
    if (status != noErr) {
        NSLog(@"Failed to install hotkey handler (OSStatus %d)", (int)status);
        exit(EXIT_FAILURE);
    }
    EventHotKeyID hid = {'lola', 1};
    EventHotKeyRef ref;
    status = RegisterEventHotKey(kVK_Space, optionKey, hid, GetApplicationEventTarget(), 0, &ref);
    if (status != noErr) {
        NSLog(@"Failed to register Option-Space hotkey (OSStatus %d)", (int)status);
        exit(EXIT_FAILURE);
    }
}

- (void)toggle {
    if (panel.isVisible) [self hide];
    else [self show];
}

- (void)show {
    NSPoint mouse = NSEvent.mouseLocation;
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *s in NSScreen.screens)
        if (NSMouseInRect(mouse, s.frame, NO)) screen = s;
    NSRect v = screen.visibleFrame;
    CGFloat top = NSMaxY(v) - v.size.height * 0.22;
    [panel setFrameTopLeftPoint:NSMakePoint(NSMidX(v) - kWidth / 2, top)];
    field.stringValue = @"";
    [self search];
    [panel makeKeyAndOrderFront:nil];
    [panel makeFirstResponder:field];
}

- (void)hide {
    [panel orderOut:nil];
}

- (void)search {
    list.results = rank(field.stringValue, apps);
    list.selected = 0;
    [self layout];
}

- (void)layout {
    NSUInteger rows = list.results.count;
    CGFloat listH = rows * kRowH, h = kFieldH + (rows ? listH + 2 * kPad : 0);
    NSRect frame = panel.frame;
    [panel setFrame:NSMakeRect(NSMinX(frame), NSMaxY(frame) - h, kWidth, h) display:NO];
    CGFloat fh = field.intrinsicContentSize.height;
    field.frame = NSMakeRect(20, h - kFieldH + (kFieldH - fh) / 2, kWidth - 40, fh);
    separator.frame = NSMakeRect(0, h - kFieldH, kWidth, 1);
    separator.hidden = !rows;
    list.frame = NSMakeRect(0, kPad, kWidth, listH);
    list.needsDisplay = YES;
}

- (void)move:(NSInteger)delta {
    NSInteger n = list.results.count;
    if (!n) return;
    list.selected = (list.selected + delta + n) % n;
    list.needsDisplay = YES;
}

- (void)launch:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)list.results.count) return;
    App *a = list.results[row];
    [self hide];
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:a.path]
                                        configuration:[NSWorkspaceOpenConfiguration configuration]
                                    completionHandler:^(NSRunningApplication *app, NSError *error) {
        if (error) NSLog(@"Failed to launch %@: %@", a.path, error);
    }];
}

- (void)controlTextDidChange:(NSNotification *)n {
    [self search];
}

- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)sel {
    if (sel == @selector(moveUp:) || sel == @selector(insertBacktab:)) [self move:-1];
    else if (sel == @selector(moveDown:) || sel == @selector(insertTab:)) [self move:1];
    else if (sel == @selector(insertNewline:)) [self launch:list.selected];
    else if (sel == @selector(cancelOperation:)) [self hide];
    else return NO;
    return YES;
}

- (void)windowDidResignKey:(NSNotification *)n {
    [self hide];
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        Launcher *launcher = [Launcher new];
        app.delegate = launcher;
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        [app run];
    }
    return 0;
}
