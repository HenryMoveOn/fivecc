// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio
#import <UIKit/UIKit.h>
#import <os/log.h>
#import <substrate.h>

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

static void (*CC5OriginalRegenerateRects)(id, SEL, id, id);
static void CC5RegenerateRectsHook(id self, SEL cmd, id identifiers, id sizes) {
    NSUInteger count = [identifiers respondsToSelector:@selector(count)] ? [identifiers count] : 0;
    const char *kind = sizes ? object_getClassName(sizes) : "nil";
    os_log(TweakLog(), "CC5_DIAG regenerateRects count=%lu sizes=%{public}s", (unsigned long)count, kind);
    if ([sizes isKindOfClass:[NSArray class]]) {
        NSUInteger n = MIN([sizes count], (NSUInteger)32);
        for (NSUInteger i = 0; i < n; i++) {
            id item = sizes[i];
            if ([item isKindOfClass:[NSValue class]]) {
                const char *type = [(NSValue *)item objCType];
                NSUInteger bytes = 0;
                NSGetSizeAndAlignment(type, &bytes, NULL);
                if (bytes <= 32) {
                    unsigned long long raw[4] = {0};
                    [(NSValue *)item getValue:raw size:bytes];
                    os_log(TweakLog(), "CC5_DIAG size[%lu] type=%{public}s bytes=%lu a=%llu b=%llu", (unsigned long)i, type, (unsigned long)bytes, raw[0], raw[1]);
                }
            }
        }
    }
    CC5OriginalRegenerateRects(self, cmd, identifiers, sizes);
}

typedef struct { unsigned long long width, height; } CC5ModuleLayoutSize;
static id (*CC5OriginalPackingRuleInit)(id, SEL, unsigned long long, unsigned long long, CC5ModuleLayoutSize);
static id CC5PackingRuleInitHook(id self, SEL cmd, unsigned long long packFrom, unsigned long long packingOrder, CC5ModuleLayoutSize sizeLimit) {
    os_log(TweakLog(), "CC5_DIAG packingRule packFrom=%llu order=%llu size=%llux%llu", packFrom, packingOrder, sizeLimit.width, sizeLimit.height);
    if (sizeLimit.width == 4) sizeLimit.width = 5;
    return CC5OriginalPackingRuleInit(self, cmd, packFrom, packingOrder, sizeLimit);
}

static void (*CC5OriginalRefreshProviders)(id, SEL);
static id (*CC5OriginalProviderInitRules)(id, SEL, id);
static id CC5ProviderInitRulesHook(id self, SEL cmd, id rules) {
    NSUInteger count = [rules respondsToSelector:@selector(count)] ? [rules count] : 0;
    os_log(TweakLog(), "CC5_DIAG providerInitRules count=%lu", (unsigned long)count);
    return CC5OriginalProviderInitRules(self, cmd, rules);
}

static void CC5RefreshProvidersHook(id self, SEL cmd) {
    os_log(TweakLog(), "CC5_DIAG refreshPositionProviders");
    CC5OriginalRefreshProviders(self, cmd);
}
static id (*CC5OriginalProviderForOrientation)(id, SEL, long);
static id CC5ProviderForOrientationHook(id self, SEL cmd, long orientation) {
    os_log(TweakLog(), "CC5_DIAG positionProvider orientation=%ld", orientation);
    return CC5OriginalProviderForOrientation(self, cmd, orientation);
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
    os_log(TweakLog(), "CC5_DIAG modularUpdate");
    CC5OriginalUpdateModules(self, cmd);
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
    if (rule && !CC5OriginalPackingRuleInit) {
        Method method = class_getInstanceMethod(rule, @selector(initWithPackFrom:packingOrder:sizeLimit:));
        os_log(TweakLog(), "CC5_DIAG ruleMethod=%{public}s", method ? "yes" : "no");
        if (method) MSHookMessageEx(rule, @selector(initWithPackFrom:packingOrder:sizeLimit:), (IMP)CC5PackingRuleInitHook, (IMP *)&CC5OriginalPackingRuleInit);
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
