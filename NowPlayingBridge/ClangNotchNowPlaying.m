// Loaded into /usr/bin/perl by NowPlayingMonitor. Since macOS 15.4 MediaRemote answers only
// Apple-signed processes, and perl is one: inside it these calls see what is playing. Prints one
// JSON line per change on stdout, and takes commands on stdin ("toggle", "next", "prev",
// "seek <seconds>"), until the app that started it is gone.

#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <unistd.h>

// The selectors below are getters that return autoreleased objects.
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"

typedef void (*GetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetBoolFn)(dispatch_queue_t, void (^)(BOOL));
typedef void (*RegisterFn)(dispatch_queue_t);
typedef Boolean (*SendCommandFn)(int, NSDictionary *);
typedef void (*SetElapsedFn)(double);
typedef void (*GetClientsFn)(dispatch_queue_t, void (^)(NSArray *));
typedef void (*GetInfoForPlayerFn)(id, void *, dispatch_queue_t, void (^)(NSDictionary *, NSError *));

static GetInfoFn getInfo;
static GetBoolFn getPlaying;
static SendCommandFn sendCommand;
static SetElapsedFn setElapsed;
static GetClientsFn getClients;
static GetInfoForPlayerFn getInfoForPlayer;
static unsigned long generation;
static NSData *lastArtSource;
static NSString *lastTrack;
/// Times the line for a new track has been held back waiting for its artwork.
static int artWaits;
static pid_t parent;
static BOOL lastPlaying;

/// macOS 14 may not have `MRNowPlayingRequest`, and then no app is sent.
static id electedClient(void) {
    Class request = NSClassFromString(@"MRNowPlayingRequest");
    if (!request || ![request respondsToSelector:@selector(localNowPlayingPlayerPath)]) return nil;
    id path = [request performSelector:@selector(localNowPlayingPlayerPath)];
    return [path respondsToSelector:@selector(client)] ? [path performSelector:@selector(client)] : nil;
}

static NSDictionary *fields(id c) {
    if (!c) return @{};
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if ([c respondsToSelector:@selector(processIdentifier)]) {
        int pid = ((int (*)(id, SEL))objc_msgSend)(c, @selector(processIdentifier));
        if (pid > 0) out[@"pid"] = @(pid);
    }
    for (NSString *key in @[@"bundleIdentifier", @"parentApplicationBundleIdentifier", @"displayName"]) {
        SEL sel = NSSelectorFromString(key);
        if (![c respondsToSelector:sel]) continue;
        id value = [c performSelector:sel];
        if ([value isKindOfClass:[NSString class]] && [value length]) out[key] = value;
    }
    return out;
}

/// A 160 px PNG, only when it differs from the one last sent for this track: a video thumbnail
/// came as 363 KB of TIFF, and the same artwork repeats with every info change.
static NSString *artwork(NSData *data) {
    if (!data.length || [data isEqualToData:lastArtSource]) return nil;
    lastArtSource = data;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                              (id)kCGImageSourceThumbnailMaxPixelSize: @160,
                              (id)kCGImageSourceCreateThumbnailWithTransform: @YES};
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) return nil;
    NSMutableData *png = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
    if (dest) {
        CGImageDestinationAddImage(dest, image, NULL);
        CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(image);
    return png.length ? [png base64EncodedStringWithOptions:0] : nil;
}

static void put(NSMutableDictionary *o, NSString *key, id value) {
    if ([value isKindOfClass:[NSString class]] && [value length]) o[key] = value;
}

static void emit(void);

/// `behind`: not the app macOS calls now playing, but one still playing under it (see `emit`).
static void send(NSDictionary *info, BOOL playing, NSDictionary *c, BOOL behind) {
    NSMutableDictionary *o = [NSMutableDictionary dictionary];
    o[@"playing"] = @(playing);
    if (behind) o[@"behind"] = @YES;
    lastPlaying = playing;
    put(o, @"title", info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
    put(o, @"artist", info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
    NSString *track = [NSString stringWithFormat:@"%@\x1f%@\x1f%@", c[@"parentApplicationBundleIdentifier"] ?: c[@"bundleIdentifier"],
                       info[@"kMRMediaRemoteNowPlayingInfoTitle"], info[@"kMRMediaRemoteNowPlayingInfoArtist"]];
    BOOL newTrack = ![track isEqualToString:lastTrack];
    // A new track's title comes a notification before its artwork: when macOS says there is
    // artwork, wait for it (up to 0.6 s) and send both at once.
    NSData *artData = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    BOOL artComing = info[@"kMRMediaRemoteNowPlayingInfoArtworkMIMEType"] || info[@"kMRMediaRemoteNowPlayingInfoArtworkIdentifier"];
    if (newTrack && !artData.length && artComing && artWaits < 5) {
        artWaits++;
        unsigned long mine = generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (mine == generation) emit();
        });
        return;
    }
    artWaits = 0;
    if (newTrack) { lastTrack = track; lastArtSource = nil; }
    put(o, @"bundle", c[@"bundleIdentifier"]);
    put(o, @"parent", c[@"parentApplicationBundleIdentifier"]);
    put(o, @"app", c[@"displayName"]);
    if (c[@"pid"]) o[@"pid"] = c[@"pid"];
    // Where playback was at `ts`; the app moves it on by `rate` from there.
    for (NSString *key in @[@"Duration", @"ElapsedTime", @"PlaybackRate"]) {
        id value = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:key]];
        if ([value isKindOfClass:[NSNumber class]]) o[key.lowercaseString] = value;
    }
    NSDate *stamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if ([stamp isKindOfClass:[NSDate class]]) {
        o[@"ts"] = @(stamp.timeIntervalSince1970);
        // Left out when it is 0 at the stamp (a player asked directly, from its track's start):
        // without it the timeline stood at 0:00.
        if (!o[@"elapsedtime"]) o[@"elapsedtime"] = @0;
    }
    NSString *art = artwork(info[@"kMRMediaRemoteNowPlayingInfoArtworkData"]);
    if (art) o[@"art"] = art;
    NSData *json = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
    if (!json) return;
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static BOOL playerPathsWork(void) {
    return [NSClassFromString(@"MRPlayerPath") instancesRespondToSelector:NSSelectorFromString(@"initWithOrigin:client:player:")]
        && [NSClassFromString(@"MROrigin") respondsToSelector:NSSelectorFromString(@"localOrigin")];
}

/// The local player path of `client`, or nil where MediaRemote lacks the classes.
static id playerPath(id client) {
    if (!playerPathsWork()) return nil;
    id origin = [NSClassFromString(@"MROrigin") performSelector:NSSelectorFromString(@"localOrigin")];
    return ((id (*)(id, SEL, id, id, id))objc_msgSend)([NSClassFromString(@"MRPlayerPath") alloc],
        NSSelectorFromString(@"initWithOrigin:client:player:"), origin, client, nil);
}

static NSString *lastBehindArtID;
static NSData *lastBehindArt;

/// A player's own info carries only the artwork's type and identifier, never its data: a track
/// that changed behind a paused video had no picture. The data is asked of that player (cached
/// by identifier, the info is read every few seconds) and put in the info.
static void withArtwork(id client, NSDictionary *info, void (^done)(NSDictionary *info)) {
    NSString *artID = info[@"kMRMediaRemoteNowPlayingInfoArtworkIdentifier"];
    Class requestClass = NSClassFromString(@"MRNowPlayingRequest");
    SEL make = NSSelectorFromString(@"initWithPlayerPath:"), ask = NSSelectorFromString(@"requestNowPlayingItemArtworkOnQueue:completion:");
    id path = playerPath(client);
    if ([info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] length] || ![artID isKindOfClass:[NSString class]] || !path
        || ![requestClass instancesRespondToSelector:make] || ![requestClass instancesRespondToSelector:ask]) {
        done(info);
        return;
    }
    void (^fill)(NSData *) = ^(NSData *data) {
        if (!data.length) { done(info); return; }
        NSMutableDictionary *full = [info mutableCopy];
        full[@"kMRMediaRemoteNowPlayingInfoArtworkData"] = data;
        done(full);
    };
    if ([artID isEqualToString:lastBehindArtID]) { fill(lastBehindArt); return; }
    __block BOOL answered = NO;
    id request = ((id (*)(id, SEL, id))objc_msgSend)([requestClass alloc], make, path);
    ((void (*)(id, SEL, id, id))objc_msgSend)(request, ask, dispatch_get_main_queue(), ^(id artwork) {
        if (answered) return;
        answered = YES;
        id data = [artwork respondsToSelector:@selector(imageData)] ? [artwork performSelector:@selector(imageData)] : nil;
        if ([data isKindOfClass:[NSData class]] && [data length]) {
            lastBehindArtID = artID;
            lastBehindArt = data;
            fill(data);
        } else {
            fill(nil);
        }
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (answered) return;
        answered = YES;
        fill(nil);
    });
}

/// macOS names one app as now playing and keeps it after it pauses: a short video in Safari stays
/// "now playing" over music that never stopped, until the music app reports its next track. So
/// while that app is paused, every other player is asked, and the first one still playing is sent.
static void playingBehind(id elected, void (^done)(id client, NSDictionary *info)) {
    if (!getClients || !getInfoForPlayer || !playerPathsWork()) {
        done(nil, nil);
        return;
    }
    getClients(dispatch_get_main_queue(), ^(NSArray *clients) {
        NSMutableArray *others = [NSMutableArray array];
        for (id c in clients) if (![c isEqual:elected]) [others addObject:c];
        NSMutableArray *answers = [NSMutableArray arrayWithCapacity:others.count];
        dispatch_group_t group = dispatch_group_create();
        for (NSUInteger i = 0; i < others.count; i++) {
            [answers addObject:[NSNull null]];
            id path = playerPath(others[i]);
            dispatch_group_enter(group);
            __block BOOL answered = NO;
            void (^answer)(NSDictionary *) = ^(NSDictionary *info) {
                if (answered) return;
                answered = YES;
                if ([info isKindOfClass:[NSDictionary class]]) answers[i] = info;
                dispatch_group_leave(group);
            };
            getInfoForPlayer(path, NULL, dispatch_get_main_queue(), ^(NSDictionary *info, NSError *error) { answer(info); });
            // A player that never answers (Safari's doesn't) must not hold the rest.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ answer(nil); });
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            for (NSUInteger i = 0; i < others.count; i++) {
                NSDictionary *info = answers[i] == [NSNull null] ? nil : answers[i];
                NSNumber *rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
                NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
                if ([rate isKindOfClass:[NSNumber class]] && rate.doubleValue > 0 && [title isKindOfClass:[NSString class]] && title.length) {
                    done(others[i], info);
                    return;
                }
            }
            done(nil, nil);
        });
    });
}

static void emit(void) {
    unsigned long mine = generation;
    getInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        getPlaying(dispatch_get_main_queue(), ^(BOOL playing) {
            id elected = electedClient();
            if (playing) { send(info, YES, fields(elected), NO); return; }
            playingBehind(elected, ^(id other, NSDictionary *otherInfo) {
                if (mine != generation) return;
                if (!other) { send(info, NO, fields(elected), NO); return; }
                withArtwork(other, otherInfo, ^(NSDictionary *full) {
                    if (mine == generation) send(full, YES, fields(other), YES);
                });
            });
        });
    });
}

/// Notifications come in bursts of two or three per change: answer the last one.
static void schedule(void) {
    unsigned long mine = ++generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (mine == generation) emit();
    });
}

enum { CommandTogglePlayPause = 2, CommandNextTrack = 4, CommandPreviousTrack = 5 };

static void command(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    NSString *verb = parts.firstObject;
    if ([verb isEqualToString:@"toggle"]) sendCommand(CommandTogglePlayPause, nil);
    else if ([verb isEqualToString:@"next"]) sendCommand(CommandNextTrack, nil);
    else if ([verb isEqualToString:@"prev"]) sendCommand(CommandPreviousTrack, nil);
    else if ([verb isEqualToString:@"seek"] && parts.count > 1 && setElapsed) setElapsed(parts[1].doubleValue);
}

/// The end of stdin is the app gone: exit.
static void listen(void) {
    static NSMutableData *pending;
    pending = [NSMutableData data];
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{
        char chunk[512];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof chunk);
        if (n <= 0) exit(0);
        [pending appendBytes:chunk length:(NSUInteger)n];
        for (;;) {
            NSRange newline = [pending rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, pending.length)];
            if (newline.location == NSNotFound) break;
            NSString *line = [[NSString alloc] initWithData:[pending subdataWithRange:NSMakeRange(0, newline.location)] encoding:NSUTF8StringEncoding];
            [pending replaceBytesInRange:NSMakeRange(0, newline.location + 1) withBytes:NULL length:0];
            if (line.length) command(line);
        }
    });
    dispatch_resume(source);
    // Kept alive by the static below.
    static dispatch_source_t keep;
    keep = source;
}

/// Called by perl as an XSUB; its arguments are ignored. Returns only by exiting.
void cn_stream(void) {
    parent = getppid();
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) { fputs("no MediaRemote\n", stderr); exit(2); }
    getInfo = (GetInfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = (GetBoolFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    RegisterFn reg = (RegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    sendCommand = (SendCommandFn)dlsym(mr, "MRMediaRemoteSendCommand");
    getClients = (GetClientsFn)dlsym(mr, "MRMediaRemoteGetNowPlayingClients");
    getInfoForPlayer = (GetInfoForPlayerFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfoForPlayer");
    setElapsed = (SetElapsedFn)dlsym(mr, "MRMediaRemoteSetElapsedTime");
    if (!getInfo || !getPlaying || !reg || !sendCommand) { fputs("MediaRemote calls missing\n", stderr); exit(2); }
    listen();
    reg(dispatch_get_main_queue());
    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil
                                                      usingBlock:^(NSNotification *note) { schedule(); }];
    }
    // The app was killed: nothing would ever write to the closed pipe, so look for it. While
    // something plays, read it again too: a stop's notification may never come.
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{
        if (getppid() != parent) exit(0);
        if (lastPlaying) schedule();
    });
    dispatch_resume(timer);
    emit();
    CFRunLoopRun();
    exit(0);
}
