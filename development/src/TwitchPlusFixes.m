#include "AppleRuntime.h"
#include "../build/PlaylistEngine.inc"

// Independent implementation. Pie was inspected as a protocol reference; no
// extension code, proxy credentials, or extension assets are bundled here.
static NSMutableDictionary *TPMappings,*TPChannels,*TPStats;
static NSURLSession *TPNetwork;
static NSObject *TPLock;
static JSContext *TPJS;
static char TPTaskKey;
static void (*TPOldData)(id,SEL,id,id,id);
static void (*TPOldComplete)(id,SEL,id,id,id);
static NSString *const TPEnabledKey=@"TwitchPlusNativeAdRecoveryEnabled";

static void TPCount(NSString *key) {
    @synchronized(TPLock) { TPStats[key]=@([TPStats[key] unsignedIntegerValue]+1); }
}
static BOOL TPEnabled(void) {
    NSUserDefaults *d=[NSUserDefaults standardUserDefaults];
    return ![d objectForKey:TPEnabledKey] || [d boolForKey:TPEnabledKey];
}
static BOOL TPAllowed(NSURL *URL) {
    NSString *host=URL.host.lowercaseString;
    return [URL.scheme.lowercaseString isEqualToString:@"https"] &&
           ([host isEqualToString:@"ttvnw.net"] || [host hasSuffix:@".ttvnw.net"]);
}
static NSString *TPLogin(NSURL *URL) {
    if(!TPAllowed(URL) || ![URL.host.lowercaseString isEqualToString:@"usher.ttvnw.net"]) return nil;
    NSString *path=URL.path;
    if(!([path hasPrefix:@"/api/channel/hls/"] || [path hasPrefix:@"/api/v2/channel/hls/"]) ||
       ![URL.pathExtension isEqualToString:@"m3u8"]) return nil;
    NSString *name=[URL.lastPathComponent substringToIndex:URL.lastPathComponent.length-5];
    const char *p=name.UTF8String; NSUInteger n=name.length;
    if(!n || n>25) return nil;
    for(NSUInteger i=0;i<n;i++) if(!((p[i]>='a'&&p[i]<='z') || (p[i]>='A'&&p[i]<='Z') ||
                                    (p[i]>='0'&&p[i]<='9') || p[i]=='_')) return nil;
    return name.lowercaseString;
}
static NSString *TPText(NSData *data) {
    if(!tp_hls_valid(data.bytes,data.length)) return nil;
    return [[NSString alloc] initWithData:data encoding:4];
}
static id TPJSCall(NSString *method,NSArray *arguments) {
    @synchronized(TPLock) {
        if(!TPJS) return nil;
        TPJS.exception=nil;
        JSValue *function=[[TPJS objectForKeyedSubscript:@"TPPlaylistEngine"] objectForKeyedSubscript:method];
        id result=[[function callWithArguments:arguments] toObject];
        if(TPJS.exception) { TPCount(@"engineErrors"); TPJS.exception=nil; return nil; }
        return result;
    }
}
static NSString *TPAttribute(NSString *line,NSString *name) {
    NSRange key=[line rangeOfString:[name stringByAppendingString:@"="]];
    if(key.location==NSNotFound) return nil;
    NSString *tail=[line substringFromIndex:key.location+key.length];
    if([tail hasPrefix:@"\""]) {
        tail=[tail substringFromIndex:1]; NSRange end=[tail rangeOfString:@"\""];
        return end.location==NSNotFound?nil:[tail substringToIndex:end.location];
    }
    return [tail componentsSeparatedByString:@","][0];
}
static NSURL *TPAbsolute(NSString *line,NSURL *base) {
    NSURL *result=[NSURL URLWithString:line relativeToURL:base].absoluteURL;
    return TPAllowed(result)?result:nil;
}
static NSMutableDictionary *TPContext(NSString *login,NSURL *masterURL) {
    @synchronized(TPLock) {
        NSMutableDictionary *context=TPChannels[login];
        BOOL same=NO;
        @synchronized(context) { same=[context[@"masterURL"] isEqualToString:masterURL.absoluteString]; }
        if(!context || !same) {
            // Prevent unlimited growth when browsing many channels / qualities.
            if(TPChannels.count>=24 || TPMappings.count>=2048) {
                [TPChannels removeAllObjects]; [TPMappings removeAllObjects];
            }
            context=[NSMutableDictionary dictionary]; context[@"login"]=login;
            context[@"identity"]=[[NSUUID UUID] UUIDString];
            context[@"masterURL"]=masterURL.absoluteString; context[@"enabled"]=@(TPEnabled());
            context[@"device"]=[[[NSUUID UUID] UUIDString] stringByReplacingOccurrencesOfString:@"-" withString:@""].lowercaseString;
            TPChannels[login]=context;
        }
        return context;
    }
}
static NSDictionary *TPMapping(NSURL *URL) {
    @synchronized(TPLock) { return TPMappings[URL.absoluteString]; }
}
static void TPRecordMaster(NSString *text,NSURL *base,NSMutableDictionary *context) {
    NSString *attributes=nil;
    for(NSString *raw in [text componentsSeparatedByString:@"\n"]) {
        NSString *line=[raw stringByReplacingOccurrencesOfString:@"\r" withString:@""];
        if([line hasPrefix:@"#EXT-X-STREAM-INF:"]) { attributes=line; continue; }
        if(!attributes || !line.length || [line hasPrefix:@"#"]) continue;
        NSURL *URL=TPAbsolute(line,base);
        if(URL && TPAttribute(attributes,@"RESOLUTION")) {
            NSDictionary *mapping=@{@"context":context,@"attributes":attributes,@"key":URL.absoluteString};
            @synchronized(TPLock) { TPMappings[URL.absoluteString]=mapping; }
        }
        attributes=nil;
    }
}
static NSData *TPFetch(NSURL *URL,NSDictionary *payload,NSString *device) {
    BOOL gql=[URL.absoluteString isEqualToString:@"https://gql.twitch.tv/gql"];
    if(!gql && !TPAllowed(URL)) return nil;
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:URL];
    request.timeoutInterval=2.0; request.HTTPShouldHandleCookies=NO;
    [request setValue:@"Mozilla/5.0" forHTTPHeaderField:@"User-Agent"];
    if(gql) {
        request.HTTPMethod=@"POST";
        request.HTTPBody=[NSJSONSerialization dataWithJSONObject:payload options:0 error:0];
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [request setValue:@"kimne78kx3ncx6brgo4mv6wki5h1ko" forHTTPHeaderField:@"Client-ID"];
        [request setValue:device forHTTPHeaderField:@"X-Device-Id"];
        [request setValue:@"https://www.twitch.tv" forHTTPHeaderField:@"Origin"];
    }
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    TPDispatchRetain(done); // ARC captures ownership in the SDK build.
    __block NSData *body=nil;
    NSURLSessionTask *task=[TPNetwork dataTaskWithRequest:request completionHandler:^(NSData *data,NSURLResponse *response,NSError *error) {
        if(!error && [(NSHTTPURLResponse *)response statusCode]==200 && data.length<=1048576 &&
           (gql || TPAllowed(response.URL))) body=data;
        dispatch_semaphore_signal(done);
        TPDispatchRelease(done);
    }];
    [task resume];
    BOOL timeout=dispatch_semaphore_wait(done,dispatch_time(0,2400000000LL))!=0;
    if(timeout) [task cancel];
    TPDispatchRelease(done);
    if(timeout) { TPCount(@"networkTimeouts"); return nil; }
    return body;
}
static NSURL *TPMaster(NSMutableDictionary *context,NSString *kind) {
    NSDictionary *metadata=nil;
    @synchronized(context) { metadata=[context copy]; }
    NSString *platform=[kind isEqualToString:@"autoplay"]?@"android":@"web";
    NSDictionary *payload=@{
        @"operationName":@"TwitchPlusNativeToken",
        @"query":@"query TwitchPlusNativeToken($tp_login:String!,$tp_kind:String!,$tp_platform:String!){streamPlaybackAccessToken(channelName:$tp_login,params:{platform:$tp_platform,playerBackend:\"mediaplayer\",playerType:$tp_kind}){signature value}}",
        @"variables":@{@"tp_login":metadata[@"login"],@"tp_kind":kind,@"tp_platform":platform}};
    NSData *bytes=TPFetch([NSURL URLWithString:@"https://gql.twitch.tv/gql"],payload,metadata[@"device"]);
    if(!bytes) return nil;
    id result=[NSJSONSerialization JSONObjectWithData:bytes options:0 error:0];
    if(![result isKindOfClass:[NSDictionary class]]) return nil;
    id data=result[@"data"]; if(![data isKindOfClass:[NSDictionary class]]) return nil;
    id token=data[@"streamPlaybackAccessToken"]; if(![token isKindOfClass:[NSDictionary class]]) return nil;
    NSString *signature=token[@"signature"],*access=token[@"value"];
    if(![signature isKindOfClass:[NSString class]] || ![access isKindOfClass:[NSString class]]) return nil;
    NSURLComponents *parts=[NSURLComponents new]; parts.scheme=@"https"; parts.host=@"usher.ttvnw.net";
    parts.path=[NSString stringWithFormat:@"/api/channel/hls/%@.m3u8",metadata[@"login"]];
    parts.queryItems=@[[NSURLQueryItem queryItemWithName:@"sig" value:signature],
        [NSURLQueryItem queryItemWithName:@"token" value:access],
        [NSURLQueryItem queryItemWithName:@"allow_source" value:@"true"],
        [NSURLQueryItem queryItemWithName:@"allow_audio_only" value:@"false"],
        [NSURLQueryItem queryItemWithName:@"playlist_include_framerate" value:@"true"],
        [NSURLQueryItem queryItemWithName:@"player_type" value:kind]];
    return parts.URL;
}
static NSDictionary *TPVariant(NSString *master,NSURL *base,NSString *wanted) {
    id selected=TPJSCall(@"variant",@[master,wanted]);
    if(![selected isKindOfClass:[NSDictionary class]]) return nil;
    NSURL *URL=TPAbsolute(selected[@"url"],base);
    return URL?@{@"url":URL,@"attributes":selected[@"attributes"]}:nil;
}
static NSURL *TPResolved(NSString *line,NSURL *base,BOOL strict) {
    NSURL *URL=[NSURL URLWithString:line relativeToURL:base].absoluteURL;
    if(![URL.scheme.lowercaseString isEqualToString:@"https"]) return nil;
    return !strict || TPAllowed(URL)?URL:nil;
}
static NSString *TPRebase(NSString *text,NSURL *base,BOOL strict) {
    NSMutableArray *lines=[NSMutableArray array];
    for(NSString *raw in [text componentsSeparatedByString:@"\n"]) {
        NSString *line=[raw stringByReplacingOccurrencesOfString:@"\r" withString:@""];
        if(line.length && ![line hasPrefix:@"#"]) {
            NSURL *URL=TPResolved(line,base,strict); if(!URL) return nil;
            line=URL.absoluteString;
        } else {
            // Resolve KEY/MAP/PART/PRELOAD-HINT URI attributes against the backup,
            // not against the URL of the intercepted original response.
            NSMutableString *rebased=[NSMutableString string]; NSString *rest=line;
            while(YES) {
                NSRange marker=[rest rangeOfString:@"URI=\""];
                if(marker.location==NSNotFound) { [rebased appendString:rest]; break; }
                NSUInteger start=marker.location+marker.length;
                NSString *tail=[rest substringFromIndex:start]; NSRange end=[tail rangeOfString:@"\""];
                if(end.location==NSNotFound) return nil;
                NSURL *URL=TPResolved([tail substringToIndex:end.location],base,strict); if(!URL) return nil;
                [rebased appendString:[rest substringToIndex:start]]; [rebased appendString:URL.absoluteString];
                rest=[tail substringFromIndex:end.location];
            }
            line=rebased;
        }
        [lines addObject:line];
    }
    return [lines componentsJoinedByString:@"\n"];
}
static NSDictionary *TPCleanSource(NSMutableDictionary *context,NSString *attributes) {
    // Parallel attempts have an overall deadline. Only Twitch HTTPS endpoints are
    // contacted, using anonymous tokens and an isolated session without cookies.
    NSMutableDictionary *search=[NSMutableDictionary dictionary];
    dispatch_group_t group=dispatch_group_create();
    for(NSString *kind in @[@"popout",@"mobile_web",@"autoplay"]) {
        dispatch_group_async(group,dispatch_get_global_queue(0,0),^{ @autoreleasepool {
            NSURL *masterURL=TPMaster(context,kind);
            NSString *master=masterURL?TPText(TPFetch(masterURL,nil,nil)):nil;
            NSDictionary *choice=master?TPVariant(master,masterURL,attributes):nil;
            NSURL *variant=choice[@"url"];
            NSString *media=variant?TPText(TPFetch(variant,nil,nil)):nil;
            if(media && [TPJSCall(@"eligible",@[media]) boolValue]) {
                NSString *rebased=TPRebase(media,variant,YES);
                if(rebased) @synchronized(search) {
                    if(!search[@"closed"] && (!search[@"body"] || ![kind isEqualToString:@"autoplay"])) {
                        search[@"body"]=rebased; search[@"url"]=variant; search[@"type"]=kind;
                        search[@"attributes"]=choice[@"attributes"];
                    }
                }
            }
        }});
    }
    dispatch_group_wait(group,dispatch_time(0,5200000000LL));
    NSDictionary *result=nil;
    @synchronized(search) {
        search[@"closed"]=@YES;
        if(search[@"body"]) @synchronized(context) {
            context[@"backupURL"]=search[@"url"]; context[@"backupAttributes"]=attributes;
            context[@"backupType"]=search[@"type"];
            context[@"backupActualAttributes"]=search[@"attributes"];
            result=@{@"body":search[@"body"],@"attributes":search[@"attributes"],@"source":search[@"url"]};
        }
    }
    // libdispatch retains an in-flight group for its work items.
    TPDispatchRelease(group);
    return result;
}
static NSData *TPTransform(NSData *body,NSURL *URL,NSDictionary *mapping,NSString *login) {
    NSString *text=TPText(body); if(!text) return body;
    if(login && [text containsString:@"#EXT-X-STREAM-INF:"]) {
        TPRecordMaster(text,URL,TPContext(login,URL)); TPCount(@"masters"); return body;
    }
    if(!mapping || ![text containsString:@"#EXTINF:"]) return body;
    TPCount(@"mediaResponses");
    NSMutableDictionary *context=mapping[@"context"];
    NSDictionary *metadata=nil;
    @synchronized(context) { metadata=[context copy]; }
    if(![metadata[@"enabled"] boolValue]) return body;
    NSString *rebased=TPRebase(text,URL,NO);
    if(!rebased) { TPCount(@"rebaseBypass"); return body; }
    NSDictionary *inspection=TPJSCall(@"inspect",@[metadata[@"identity"],mapping[@"key"],mapping[@"attributes"],rebased]);
    if(![inspection isKindOfClass:[NSDictionary class]]) { TPCount(@"engineBypass"); return body; }
    if([inspection[@"unsupported"] boolValue]) { TPCount(@"unsupportedFormatBypass"); return body; }
    BOOL needsBackup=[inspection[@"needsBackup"] boolValue];
    if(needsBackup) TPCount(@"adResponses");
    // A response filter never calls play(), seeks, or reloads the player.
    // Paused streams stay paused, including requests already in flight.
    if(needsBackup && [NSThread isMainThread]) { TPCount(@"mainThreadBypass"); return body; }
    NSDictionary *replacement=nil; NSURL *cached=nil; NSString *cachedAttributes=nil;
    if(needsBackup) @synchronized(context) {
        if([context[@"backupAttributes"] isEqualToString:mapping[@"attributes"]]) cached=context[@"backupURL"];
        cachedAttributes=context[@"backupActualAttributes"];
    }
    if(cached) {
        NSString *media=TPText(TPFetch(cached,nil,nil));
        if(media && [TPJSCall(@"eligible",@[media]) boolValue]) {
            NSString *clean=TPRebase(media,cached,YES);
            if(clean) replacement=@{@"body":clean,@"attributes":cachedAttributes,@"source":cached};
        }
    }
    if(needsBackup && !replacement) {
        NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate]; BOOL search=NO;
        @synchronized(context) {
            if(![context[@"busy"] boolValue] && now>=[context[@"retryAfter"] doubleValue]) {
                context[@"busy"]=@YES; search=YES;
            }
        }
        if(search) {
            replacement=TPCleanSource(context,mapping[@"attributes"]);
            @synchronized(context) {
                context[@"busy"]=@NO;
                context[@"retryAfter"]=@([NSDate timeIntervalSinceReferenceDate]+(replacement?0:15));
            }
        }
    }
    NSDictionary *rendered=TPJSCall(@"process",@[metadata[@"identity"],mapping[@"key"],mapping[@"attributes"],rebased,text,
        replacement[@"body"]?:@"",replacement[@"attributes"]?:@"",[replacement[@"source"] absoluteString]?:@""]);
    if(![rendered isKindOfClass:[NSDictionary class]] || ![rendered[@"body"] isKindOfClass:[NSString class]]) return body;
    if([rendered[@"noSource"] boolValue]) TPCount(@"noCleanSource");
    if([rendered[@"held"] boolValue]) TPCount(@"heldResponses");
    if([rendered[@"backup"] boolValue]) TPCount(@"substitutedResponses");
    return [rendered[@"body"] dataUsingEncoding:4];
}
static void TPData(id self,SEL selector,NSURLSession *session,NSURLSessionTask *task,NSData *data) {
    NSMutableDictionary *slot=objc_getAssociatedObject(task,&TPTaskKey);
    if(!slot) {
        NSURL *URL=task.currentRequest.URL?:task.originalRequest.URL;
        NSString *login=TPLogin(URL)?:TPLogin(task.originalRequest.URL);
        NSDictionary *mapping=TPMapping(URL)?:TPMapping(task.originalRequest.URL);
        if(!TPAllowed(URL) || (!login && !mapping) || [(NSHTTPURLResponse *)task.response statusCode]!=200) {
            TPOldData(self,selector,session,task,data); return;
        }
        slot=[NSMutableDictionary dictionary]; slot[@"body"]=[NSMutableData data]; slot[@"url"]=URL;
        if(login) slot[@"login"]=login; if(mapping) slot[@"mapping"]=mapping;
        objc_setAssociatedObject(task,&TPTaskKey,slot,1);
    }
    NSMutableData *buffer=slot[@"body"];
    if([slot[@"passthrough"] boolValue]) { TPOldData(self,selector,session,task,data); return; }
    if(!tp_buffer_fits(buffer.length,data.length,1048576)) {
        if(buffer.length) TPOldData(self,selector,session,task,buffer);
        slot[@"passthrough"]=@YES; [slot removeObjectForKey:@"body"];
        TPCount(@"oversizedBypass"); TPOldData(self,selector,session,task,data); return;
    }
    [buffer appendData:data];
}
static void TPComplete(id self,SEL selector,NSURLSession *session,NSURLSessionTask *task,NSError *error) {
    NSDictionary *slot=objc_getAssociatedObject(task,&TPTaskKey);
    objc_setAssociatedObject(task,&TPTaskKey,nil,1);
    if(slot && ![slot[@"passthrough"] boolValue] && !error) {
        // Keep slow backup requests off IVS's serial delegate queue. Other
        // segment/audio tasks can complete while this manifest is transformed.
        dispatch_async(dispatch_get_global_queue(0,0),^{ @autoreleasepool {
            NSData *result=TPTransform(slot[@"body"],slot[@"url"],slot[@"mapping"],slot[@"login"]);
            [session.delegateQueue addOperationWithBlock:^{
                if(result.length) TPOldData(self,@selector(URLSession:dataTask:didReceiveData:),session,task,result);
                TPOldComplete(self,selector,session,task,nil);
            }];
        }});
        return;
    }
    TPOldComplete(self,selector,session,task,error);
}

static void (*TPOldDiscoveryLayout)(id,SEL);

static void TPDiscoveryLayout(UIViewController *self,SEL selector) {
    TPOldDiscoveryLayout(self,selector);
    for(UIViewController *controller=self;controller;controller=controller.parentViewController) {
        UINavigationItem *navigation=controller.navigationItem;
        // Apple ignores hidesSharedBackground for multi-item groups. Split these
        // into one-item groups while retaining each original item, action and menu.
        if([navigation respondsToSelector:@selector(trailingItemGroups)]) {
            NSArray *groups=navigation.trailingItemGroups; BOOL split=NO;
            for(UIBarButtonItemGroup *group in groups) {
                if(group.barButtonItems.count>1) { split=YES; break; }
            }
            if(split) {
                NSMutableArray *single=[NSMutableArray array];
                for(UIBarButtonItemGroup *group in groups)
                    for(UIBarButtonItem *item in group.barButtonItems)
                        [single addObject:[[UIBarButtonItemGroup alloc] initWithBarButtonItems:@[item] representativeItem:nil]];
                navigation.trailingItemGroups=single; TPCount(@"toolbarGroupsSplit");
            }
        }
        for(UIBarButtonItem *item in controller.navigationItem.rightBarButtonItems) {
            if([item respondsToSelector:@selector(setHidesSharedBackground:)] && !item.hidesSharedBackground) item.hidesSharedBackground=YES;
            if([item respondsToSelector:@selector(setSharesBackground:)] && item.sharesBackground) item.sharesBackground=NO;
        }
    }
}
static IMP TPHook(const char *className,SEL selector,IMP replacement) {
    Class class=objc_getClass(className); if(!class) return 0;
    Method method=class_getInstanceMethod(class,selector); if(!method) return 0;
    IMP original=method_getImplementation(method);
    if(!class_addMethod(class,selector,replacement,method_getTypeEncoding(method))) method_setImplementation(method,replacement);
    return original;
}

@interface TwitchPlusFixActions:NSObject
- (void)diagnostics:(UIView *)sender;
@end
static TwitchPlusFixActions *TPActions;
@implementation TwitchPlusFixActions
- (void)diagnostics:(UIView *)sender {
    NSMutableString *text=[NSMutableString string];
    [text appendString:@"TwitchPlus Beta 5 runtime diagnostics\n"];
    @synchronized(TPLock) {
        for(NSString *key in TPStats) [text appendFormat:@"%@: %@\n",key,TPStats[key]];
    }
    [text appendFormat:@"Ad filter setting (next stream): %d\n",TPEnabled()];
    UIWindow *window=sender.window;
    [text appendFormat:@"Window %.0fx%.0f; idiom %ld; safe insets L%.0f R%.0f\n",
        window.bounds.size.width,window.bounds.size.height,(long)[UIDevice currentDevice].userInterfaceIdiom,
        window.safeAreaInsets.left,window.safeAreaInsets.right];
    [UIPasteboard generalPasteboard].string=text;
    id responder=sender;
    for(NSUInteger n=0;responder && n<40 && ![responder isKindOfClass:[UIViewController class]];n++) responder=[responder nextResponder];
    if([responder isKindOfClass:[UIViewController class]]) {
        UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Diagnostics copied" message:text preferredStyle:1];
        [alert addAction:[UIAlertAction actionWithTitle:@"Done" style:0 handler:nil]];
        [(UIViewController *)responder presentViewController:alert animated:YES completion:nil];
    }
}
@end

__attribute__((visibility("default"))) void tp_add_diagnostics(UIStackView *stack) {
    UIButton *button=[UIButton buttonWithType:1]; [button setTitle:@"Copy runtime diagnostics" forState:0];
    [button addTarget:TPActions action:@selector(diagnostics:) forControlEvents:64];
    [button.heightAnchor constraintEqualToConstant:44].active=YES; [stack addArrangedSubview:button];
}

static BOOL TPInstalled;
static void TPInstall(NSUInteger attempt) {
    if(TPInstalled) return;
    Class delegate=objc_getClass("IVSPlayerURLSessionDelegate");
    Method data=class_getInstanceMethod(delegate,@selector(URLSession:dataTask:didReceiveData:));
    Method complete=class_getInstanceMethod(delegate,@selector(URLSession:task:didCompleteWithError:));
    if(!data || !complete) {
        TPStats[@"networkHooksInstalled"]=@NO;
        if(attempt<20) dispatch_after(dispatch_time(0,250000000),dispatch_get_main_queue(),^{TPInstall(attempt+1);});
        return;
    }
    TPInstalled=YES;
    dlopen("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore",2);
    Class javascript=objc_getClass("JSContext");
    if(javascript) {
        TPJS=[javascript new];
        [TPJS evaluateScript:[NSString stringWithUTF8String:(const char *)TPPlaylistEngineScript]];
        if(TPJS.exception) TPJS=nil;
    }
    TPStats[@"playlistEngineInstalled"]=@(TPJS!=nil);
    // Publish original network IMPs before replacing either method; callbacks
    // already in flight must never observe an uninitialized original pointer.
    TPOldData=(void *)method_getImplementation(data);
    TPOldComplete=(void *)method_getImplementation(complete);
    TPOldData=(void *)TPHook("IVSPlayerURLSessionDelegate",@selector(URLSession:dataTask:didReceiveData:),(IMP)TPData);
    TPOldComplete=(void *)TPHook("IVSPlayerURLSessionDelegate",@selector(URLSession:task:didCompleteWithError:),(IMP)TPComplete);
    TPOldDiscoveryLayout=(void *)TPHook("_TtC6Twitch30DiscoveryFeedTabViewController",@selector(viewDidLayoutSubviews),(IMP)TPDiscoveryLayout);
    @synchronized(TPLock) {
        TPStats[@"networkHooksInstalled"]=@(TPOldData && TPOldComplete);
    }
}
#ifndef TP_LAYOUT_TEST
__attribute__((constructor)) static void TPInitialize(void) {
    @autoreleasepool {
        TPLock=[NSObject new]; TPStats=[NSMutableDictionary dictionary];
        TPMappings=[NSMutableDictionary dictionary]; TPChannels=[NSMutableDictionary dictionary];
        TPActions=[TwitchPlusFixActions new];
        NSURLSessionConfiguration *config=[NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.HTTPShouldSetCookies=NO; config.HTTPCookieStorage=nil; config.URLCredentialStorage=nil; config.URLCache=nil;
        config.timeoutIntervalForRequest=2; config.timeoutIntervalForResource=3;
        TPNetwork=[NSURLSession sessionWithConfiguration:config];
        // Retry on the main queue: avoid depending on executable-class realization
        // order during dyld initialization of an injected library.
        dispatch_async(dispatch_get_main_queue(),^{TPInstall(0);});
    }
}
#endif

