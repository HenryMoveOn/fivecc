// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio
#import <UIKit/UIKit.h>
#import <os/log.h>
#import <substrate.h>
#import <objc/runtime.h>

static os_log_t TweakLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create(APELIN_PACKAGE_ID, "tweak"); });
    return log;
}

static void (*CC5OriginalDidFinishLaunching)(id, SEL, id);
static void CC5DidFinishLaunching(id self, SEL cmd, id application) {
    if (CC5OriginalDidFinishLaunching) CC5OriginalDidFinishLaunching(self, cmd, application);
    os_log(TweakLog(), "ApelinHooked %{public}s -[SpringBoard applicationDidFinishLaunching:]", APELIN_BUILD_ID);
}

typedef struct { unsigned long long width, height; } CC5ModuleLayoutSize;
typedef struct { unsigned long long x, y; } CC5ModuleLayoutPoint;
typedef struct { CC5ModuleLayoutPoint origin; CC5ModuleLayoutSize size; } CC5ModuleLayoutRect;

static void CC5WidenProvider(id provider) {
    Ivar rulesIvar = class_getInstanceVariable(object_getClass(provider), "_packingRules");
    if (!rulesIvar) return;
    id rules = object_getIvar(provider, rulesIvar);
    if (![rules isKindOfClass:NSArray.class] || [rules count] != 1) return;
    id rule = [rules firstObject];
    if (object_getClass(rule) != objc_getClass("CCUIControlCenterPositionProviderPackingRule")) return;
    Ivar limitIvar = class_getInstanceVariable(object_getClass(rule), "_sizeLimit");
    const char *type = limitIvar ? ivar_getTypeEncoding(limitIvar) : NULL;
    if (!type || strcmp(type, "{CCUILayoutSize=\"width\"Q\"height\"Q}") != 0) return;
    void *field = (char *)(__bridge void *)rule + ivar_getOffset(limitIvar);
    CC5ModuleLayoutSize limit;
    memcpy(&limit, field, sizeof(limit));
    if (limit.height != ULLONG_MAX) return;
    if (limit.width == 5) return;
    if (limit.width != 4) return;
    limit.width = 5;
    memcpy(field, &limit, sizeof(limit));
    os_log(TweakLog(), "CC5_PROVIDER widened packing limit to five columns");
}

static void (*CC5OriginalRegenerateRects)(id, SEL, id, id);
static void CC5RegenerateRectsHook(id self, SEL cmd, id identifiers, id sizes) {
    CC5WidenProvider(self);
    CC5OriginalRegenerateRects(self, cmd, identifiers, sizes);
}

static void CC5TraceObject(id object) {
    unsigned int count = 0;
    Class cls = object_getClass(object);
    os_log(TweakLog(), "CC5_PROVIDER class=%{public}s", class_getName(cls));
    Ivar *ivars = class_copyIvarList(cls, &count);
    for (unsigned int i = 0; i < count; i++) {
        Ivar ivar = ivars[i];
        const char *name = ivar_getName(ivar);
        const char *type = ivar_getTypeEncoding(ivar);
        if (type && *type == '@') {
            id value = object_getIvar(object, ivar);
            os_log(TweakLog(), "CC5_PROVIDER %{public}s class=%{public}s", name, value ? object_getClassName(value) : "nil");
            if ([value isKindOfClass:NSArray.class]) {
                Class rule = objc_getClass("CCUIControlCenterPositionProviderPackingRule");
                for (id item in (NSArray *)value) {
                    if (rule && [item isKindOfClass:rule]) CC5TraceObject(item);
                    else break;
                }
            }
        } else if (type && (*type == 'Q' || *type == '{')) {
            NSUInteger length = 0;
            NSGetSizeAndAlignment(type, &length, NULL);
            unsigned long long values[4] = {0};
            if (length <= sizeof(values)) {
                memcpy(values, (const char *)(__bridge const void *)object + ivar_getOffset(ivar), length);
                os_log(TweakLog(), "CC5_PROVIDER %{public}s %{public}s = %llu,%llu,%llu,%llu", name, type, values[0], values[1], values[2], values[3]);
            }
        }
    }
    free(ivars);
}

static void CC5TraceNetwork(UIView *view, NSUInteger depth, BOOL inNetwork, NSUInteger *budget) {
    if (depth > 24 || !*budget) return;
    NSString *name = NSStringFromClass(view.class);
    BOOL network = inNetwork || [name containsString:@"Connectivity"] || [name containsString:@"Network"] || [name containsString:@"Wifi"] || [name containsString:@"WiFi"] || [name containsString:@"Airplane"] || [name containsString:@"Bluetooth"];
    --*budget;
    os_log(TweakLog(), "CC5_VIEW depth=%lu network=%d class=%{public}@ children=%lu frame=%{public}@ bounds=%{public}@", (unsigned long)depth, network, name, (unsigned long)view.subviews.count, NSStringFromCGRect(view.frame), NSStringFromCGRect(view.bounds));
    NSUInteger childCount = view.subviews.count;
    if (network) childCount = MIN(childCount, 10);
    for (NSUInteger index = 0; index < childCount; index++) CC5TraceNetwork(view.subviews[index], depth + 1, network, budget);
}

static char CC5OriginalSubviewTransformKey;

// 网络模块的按钮（CCUILabeledRoundButton）的直接父视图是一个普通 UIScrollView，常驻 6 个
// 按钮（第三行裁剪在可视区外），类名不含 Connectivity/Network 等字样；按容器内按钮数量与
// 一致尺寸识别，逐个围绕自身中心缩放到 80%，再按可见按钮（2×2）的包围盒整体平移到容器中心。
static void CC5CenterNetworkSubviews(UIView *view, NSUInteger depth) {
    if (depth > 30) return;
    Class labeledButtonClass = objc_getClass("CCUILabeledRoundButton");
    if (labeledButtonClass) {
        NSMutableArray<UIView *> *buttons = [NSMutableArray array];
        CGFloat minWidth = CGFLOAT_MAX, maxWidth = 0.0;
        CGFloat minHeight = CGFLOAT_MAX, maxHeight = 0.0;
        for (UIView *child in view.subviews) {
            if (![child isKindOfClass:labeledButtonClass]) continue;
            CGFloat width = child.bounds.size.width, height = child.bounds.size.height;
            if (width <= 0.0 || height <= 0.0) continue;
            minWidth = MIN(minWidth, width);
            maxWidth = MAX(maxWidth, width);
            minHeight = MIN(minHeight, height);
            maxHeight = MAX(maxHeight, height);
            [buttons addObject:child];
        }
        BOOL uniform = buttons.count >= 4 && minWidth > 0.0 && maxWidth / minWidth < 1.25 && maxHeight / minHeight < 1.25;
        if (uniform && view.bounds.size.width > 0.0 && view.bounds.size.height > 0.0) {
            // 可见按钮（中心落在容器可视区内的，即 2×2 四个主按钮）的包围盒中心。
            CGFloat minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX;
            CGFloat minY = CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
            NSUInteger visible = 0;
            for (UIView *child in buttons) {
                CGPoint center = child.center;
                if (CGRectContainsPoint(view.bounds, center)) {
                    minX = MIN(minX, center.x);
                    maxX = MAX(maxX, center.x);
                    minY = MIN(minY, center.y);
                    maxY = MAX(maxY, center.y);
                    visible++;
                }
            }
            CGFloat dx = 0.0, dy = 0.0;
            if (visible >= 4) {
                dx = CGRectGetMidX(view.bounds) - (minX + maxX) * 0.5;
                dy = CGRectGetMidY(view.bounds) - (minY + maxY) * 0.5;
            }
            for (UIView *child in buttons) {
                NSValue *saved = objc_getAssociatedObject(child, &CC5OriginalSubviewTransformKey);
                if (!saved) {
                    saved = [NSValue valueWithCGAffineTransform:child.transform];
                    objc_setAssociatedObject(child, &CC5OriginalSubviewTransformKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                CGAffineTransform transform = CGAffineTransformScale(saved.CGAffineTransformValue, 0.8, 0.8);
                if (fabs(dx) > 0.5 || fabs(dy) > 0.5) transform = CGAffineTransformTranslate(transform, dx, dy);
                if (!CGAffineTransformEqualToTransform(child.transform, transform)) child.transform = transform;
            }
            os_log(TweakLog(), "CC5_NETWORK scaledCentered container=%{public}@ bounds=%{public}@ buttons=%lu visible=%lu boxCenter=(%.1f,%.1f) dx=%.1f dy=%.1f scale=0.8",
                   NSStringFromClass(view.class), NSStringFromCGRect(view.bounds),
                   (unsigned long)buttons.count, (unsigned long)visible,
                   visible >= 4 ? (minX + maxX) * 0.5 : 0.0, visible >= 4 ? (minY + maxY) * 0.5 : 0.0, dx, dy);
        }
    }
    for (UIView *child in view.subviews) CC5CenterNetworkSubviews(child, depth + 1);
}

static id (*CC5OriginalProviderInitRules)(id, SEL, id);
static id CC5ProviderInitRulesHook(id self, SEL cmd, id rules) {
    id result = CC5OriginalProviderInitRules(self, cmd, rules);
    if (result) CC5WidenProvider(result);
    return result;
}

static void (*CC5OriginalRefreshProviders)(id, SEL);

static void CC5RefreshProvidersHook(id self, SEL cmd) {
    os_log(TweakLog(), "CC5_DIAG refreshPositionProviders");
    CC5OriginalRefreshProviders(self, cmd);
}
static id (*CC5OriginalProviderForOrientation)(id, SEL, long);
static id CC5ProviderForOrientationHook(id self, SEL cmd, long orientation) {
    id provider = CC5OriginalProviderForOrientation(self, cmd, orientation);
    static CFTimeInterval lastTrace;
    CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (provider && orientation == UIInterfaceOrientationPortrait && now - lastTrace > 3) {
        lastTrace = now;
        CC5TraceObject(provider);
        __weak UIViewController *controller = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
            NSUInteger budget = 40;
            UIView *root = controller.viewIfLoaded.window ?: controller.viewIfLoaded;
            if (root) CC5TraceNetwork(root, 0, NO, &budget);
        });
    }
    return provider;
}

static CGFloat (*CC5OriginalItemEdgeSize)(id, SEL);
static CGFloat CC5ItemEdgeSizeHook(id self, SEL cmd) {
    CGFloat value = CC5OriginalItemEdgeSize(self, cmd);
    return value * 0.8;
}
static CGFloat (*CC5OriginalItemSpacing)(id, SEL);
static CGFloat CC5ItemSpacingHook(id self, SEL cmd) {
    CGFloat value = CC5OriginalItemSpacing(self, cmd);
    return value * 0.8;
}

static void CC5InstallLayoutDiagnostics(void);
static id (*CC5OriginalControlCenterWindowInit)(id, SEL, id, id, id, long, id);
static id CC5ControlCenterWindowInitHook(id self, SEL cmd, id scene, id root, id strategy, long role, id debugName) {
    CC5InstallLayoutDiagnostics();
    id result = CC5OriginalControlCenterWindowInit(self, cmd, scene, root, strategy, role, debugName);
    os_log(TweakLog(), "CC5_DIAG controlCenterWindowInit");
    return result;
}

static void (*CC5OriginalUpdateModules)(id, SEL);
static void CC5UpdateModulesHook(id self, SEL cmd) {
    os_log(TweakLog(), "CC5_HIT updateModules class=%{public}s", object_getClassName(self));
    CC5OriginalUpdateModules(self, cmd);
    UIView *root = [self viewIfLoaded];
    if (root) CC5CenterNetworkSubviews(root, 0);
}

static void (*CC5OriginalCollectionLayout)(id, SEL);
static void CC5CollectionLayoutHook(id self, SEL cmd) {
    os_log(TweakLog(), "CC5_LAYOUT_ENTER controller=%{public}s", object_getClassName(self));
    CC5OriginalCollectionLayout(self, cmd);
    UIView *root = [self viewIfLoaded];
    os_log(TweakLog(), "CC5_LAYOUT_ROOT root=%{public}@", root ? NSStringFromClass(root.class) : @"nil");
    if (root) {
        static CFTimeInterval lastTrace;
        CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - lastTrace > 1.0) {
            lastTrace = now;
            NSUInteger budget = 500;
            os_log(TweakLog(), "CC5_VIEWTRACE controller=%{public}s root=%{public}@", object_getClassName(self), NSStringFromClass(root.class));
            CC5TraceNetwork(root, 0, NO, &budget);
        }
        CC5CenterNetworkSubviews(root, 0);
    }
}

static void CC5InstallLayoutDiagnostics(void) {
    Class options = objc_getClass("CCUILayoutOptions");
    if (options) {
        SEL edge = @selector(itemEdgeSize);
        SEL spacing = @selector(itemSpacing);
        if (class_getInstanceMethod(options, edge) && !CC5OriginalItemEdgeSize) {
            MSHookMessageEx(options, edge, (IMP)CC5ItemEdgeSizeHook, (IMP *)&CC5OriginalItemEdgeSize);
            os_log(TweakLog(), "CC5_DIAG itemEdgeSizeHook=yes");
        }
        if (class_getInstanceMethod(options, spacing) && !CC5OriginalItemSpacing) {
            MSHookMessageEx(options, spacing, (IMP)CC5ItemSpacingHook, (IMP *)&CC5OriginalItemSpacing);
            os_log(TweakLog(), "CC5_DIAG itemSpacingHook=yes");
        }
    }
    Class modular = objc_getClass("CCUIModularControlCenterOverlayViewController");
    if (modular) {
        SEL update = NSSelectorFromString(@"_updateModuleLayout");
        if (class_getInstanceMethod(modular, update) && !CC5OriginalUpdateModules) {
            MSHookMessageEx(modular, update, (IMP)CC5UpdateModulesHook, (IMP *)&CC5OriginalUpdateModules);
            os_log(TweakLog(), "CC5_DIAG modularUpdateMethod=yes");
        }
    }
    Class collection = objc_getClass("CCUIModuleCollectionViewController");
    if (collection) {
        SEL layout = @selector(viewDidLayoutSubviews);
        if (class_getInstanceMethod(collection, layout) && !CC5OriginalCollectionLayout) {
            MSHookMessageEx(collection, layout, (IMP)CC5CollectionLayoutHook, (IMP *)&CC5OriginalCollectionLayout);
            os_log(TweakLog(), "CC5_DIAG collectionLayoutHook=yes");
        }
        SEL refresh = NSSelectorFromString(@"_refreshPositionProviders");
        if (class_getInstanceMethod(collection, refresh) && !CC5OriginalRefreshProviders) {
            MSHookMessageEx(collection, refresh, (IMP)CC5RefreshProvidersHook, (IMP *)&CC5OriginalRefreshProviders);
            os_log(TweakLog(), "CC5_DIAG refreshMethod=yes");
        }
        SEL providerSEL = NSSelectorFromString(@"_positionProviderForInterfaceOrientation:");
        if (class_getInstanceMethod(collection, providerSEL) && !CC5OriginalProviderForOrientation) {
            MSHookMessageEx(collection, providerSEL, (IMP)CC5ProviderForOrientationHook, (IMP *)&CC5OriginalProviderForOrientation);
            os_log(TweakLog(), "CC5_DIAG orientationMethod=yes");
        }
    }
    Class provider = objc_getClass("CCUIControlCenterPositionProvider");
    Class rule = objc_getClass("CCUIControlCenterPositionProviderPackingRule");
    os_log(TweakLog(), "CC5_DIAG classes provider=%{public}s rule=%{public}s", provider ? "yes" : "no", rule ? "yes" : "no");
    if (provider && !CC5OriginalProviderInitRules) {
        SEL initRules = NSSelectorFromString(@"initWithPackingRules:");
        Method method = class_getInstanceMethod(provider, initRules);
        os_log(TweakLog(), "CC5_DIAG providerInitRulesMethod=%{public}s", method ? "yes" : "no");
        if (method) MSHookMessageEx(provider, initRules, (IMP)CC5ProviderInitRulesHook, (IMP *)&CC5OriginalProviderInitRules);
    }
    if (provider && !CC5OriginalRegenerateRects) {
        Method method = class_getInstanceMethod(provider, @selector(regenerateRectsWithOrderedIdentifiers:orderedSizes:));
        os_log(TweakLog(), "CC5_DIAG providerMethod=%{public}s", method ? "yes" : "no");
        if (method) MSHookMessageEx(provider, @selector(regenerateRectsWithOrderedIdentifiers:orderedSizes:), (IMP)CC5RegenerateRectsHook, (IMP *)&CC5OriginalRegenerateRects);
    }
}

__attribute__((constructor)) static void CC5Initialize(void) {
    os_log(TweakLog(), "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());
    Class springBoard = objc_getClass("SpringBoard");
    Class window = objc_getClass("SBControlCenterWindow");
    if (window) {
        SEL initSEL = NSSelectorFromString(@"initWithWindowScene:rootViewController:layoutStrategy:role:debugName:");
        if (class_getInstanceMethod(window, initSEL)) {
            MSHookMessageEx(window, initSEL, (IMP)CC5ControlCenterWindowInitHook, (IMP *)&CC5OriginalControlCenterWindowInit);
            os_log(TweakLog(), "CC5_DIAG windowInitMethod=yes");
        }
    }
    if (!springBoard) return;
    MSHookMessageEx(springBoard, @selector(applicationDidFinishLaunching:), (IMP)CC5DidFinishLaunching, (IMP *)&CC5OriginalDidFinishLaunching);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CC5InstallLayoutDiagnostics();
    });
}
