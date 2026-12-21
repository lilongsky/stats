#import <Foundation/Foundation.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <mach/mach_time.h>
#include <string.h>
#include "CTelemetryBridge.h"

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;

#define IOHIDEventFieldBase(type) ((type) << 16)

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
extern CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef property);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

@interface StatHIDCache : NSObject {
    IOHIDEventSystemClientRef _client;
    NSArray *_services;
    NSDictionary<NSString *, NSNumber *> *_productIndex;
    int _page;
    int _usage;
    double _lastRefresh;
}
- (instancetype)initWithPage:(int)page usage:(int)usage;
- (int)readEventType:(int32_t)eventType into:(StatHIDSensorEntry *)outEntries maxCount:(int)maxCount;
- (BOOL)readSingle:(NSString *)product eventType:(int32_t)eventType value:(double *)outValue;
- (void)reset;
@end

static NSMutableDictionary<NSString *, StatHIDCache *> *gCaches = nil;

static StatHIDCache *stat_hid_cache(int page, int usage) {
    if (!gCaches) {
        gCaches = [[NSMutableDictionary alloc] init];
    }
    NSString *key = [NSString stringWithFormat:@"%d:%d", page, usage];
    StatHIDCache *cache = gCaches[key];
    if (!cache) {
        cache = [[StatHIDCache alloc] initWithPage:page usage:usage];
        gCaches[key] = cache;
    }
    return cache;
}

@implementation StatHIDCache

- (instancetype)initWithPage:(int)page usage:(int)usage {
    self = [super init];
    if (self) {
        _page = page;
        _usage = usage;
        _client = NULL;
        _services = nil;
        _productIndex = nil;
        _lastRefresh = 0;
    }
    return self;
}

- (void)dealloc {
    [self reset];
}

- (void)reset {
    if (_client) {
        CFRelease(_client);
        _client = NULL;
    }
    _services = nil;
    _productIndex = nil;
    _lastRefresh = 0;
}

- (void)refreshIfNeeded {
    double now = stat_monotonic_seconds();
    if (_client && _services && (now - _lastRefresh) < 120.0) {
        return;
    }
    if (!_client) {
        _client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if (!_client) {
            return;
        }
        NSDictionary *matching = @{
            @"PrimaryUsagePage": @(_page),
            @"PrimaryUsage": @(_usage),
        };
        IOHIDEventSystemClientSetMatching(_client, (__bridge CFDictionaryRef)matching);
    }
    CFArrayRef raw = IOHIDEventSystemClientCopyServices(_client);
    if (!raw) {
        _services = @[];
        _productIndex = @{};
        _lastRefresh = now;
        return;
    }
    NSArray *services = (__bridge_transfer NSArray *)raw;
    NSMutableDictionary<NSString *, NSNumber *> *index = [NSMutableDictionary dictionaryWithCapacity:services.count];
    for (NSUInteger i = 0; i < services.count; i++) {
        IOHIDServiceClientRef svc = (__bridge IOHIDServiceClientRef)services[i];
        CFTypeRef prop = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
        if (prop) {
            if (CFGetTypeID(prop) == CFStringGetTypeID()) {
                NSString *name = (__bridge NSString *)prop;
                if (name.length > 0 && !index[name]) {
                    index[name] = @(i);
                }
            }
            CFRelease(prop);
        }
    }
    _services = services;
    _productIndex = index;
    _lastRefresh = now;
}

- (int)readEventType:(int32_t)eventType into:(StatHIDSensorEntry *)outEntries maxCount:(int)maxCount {
    if (!outEntries || maxCount <= 0) return 0;
    [self refreshIfNeeded];
    if (!_services || _services.count == 0) return 0;

    int32_t field = IOHIDEventFieldBase(eventType);
    int written = 0;
    NSUInteger count = _services.count;
    for (NSUInteger i = 0; i < count && written < maxCount; i++) {
        IOHIDServiceClientRef svc = (__bridge IOHIDServiceClientRef)_services[i];
        CFTypeRef prop = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
        if (!prop) continue;
        NSString *name = nil;
        if (CFGetTypeID(prop) == CFStringGetTypeID()) {
            name = (__bridge_transfer NSString *)prop;
        } else {
            CFRelease(prop);
            continue;
        }
        if (name.length == 0) continue;

        IOHIDEventRef event = IOHIDServiceClientCopyEvent(svc, eventType, 0, 0);
        if (!event) continue;
        double val = IOHIDEventGetFloatValue(event, field);
        CFRelease(event);
        if (val != val) continue; // NaN guard

        const char *utf8 = name.UTF8String;
        if (!utf8) continue;
        strlcpy(outEntries[written].name, utf8, sizeof(outEntries[written].name));
        outEntries[written].value = val;
        written++;
    }
    return written;
}

- (BOOL)readSingle:(NSString *)product eventType:(int32_t)eventType value:(double *)outValue {
    if (!product || product.length == 0 || !outValue) return NO;
    [self refreshIfNeeded];
    NSNumber *idx = _productIndex[product];
    if (!idx) return NO;
    NSUInteger i = idx.unsignedIntegerValue;
    if (i >= _services.count) return NO;
    IOHIDServiceClientRef svc = (__bridge IOHIDServiceClientRef)_services[i];
    IOHIDEventRef event = IOHIDServiceClientCopyEvent(svc, eventType, 0, 0);
    if (!event) return NO;
    double val = IOHIDEventGetFloatValue(event, IOHIDEventFieldBase(eventType));
    CFRelease(event);
    if (val != val) return NO;
    *outValue = val;
    return YES;
}

@end

static NSObject *stat_hid_lock(void) {
    static NSObject *lockObj = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lockObj = [[NSObject alloc] init];
    });
    return lockObj;
}

int stat_hid_read_sensors(int page, int usage, int32_t eventType, StatHIDSensorEntry *outEntries, int maxCount) {
    @autoreleasepool {
        @synchronized(stat_hid_lock()) {
            StatHIDCache *cache = stat_hid_cache(page, usage);
            return [cache readEventType:eventType into:outEntries maxCount:maxCount];
        }
    }
}

bool stat_hid_read_single_sensor(int page, int usage, int32_t eventType, const char *productName, double *outValue) {
    if (!productName || !outValue) return false;
    @autoreleasepool {
        @synchronized(stat_hid_lock()) {
            StatHIDCache *cache = stat_hid_cache(page, usage);
            NSString *name = [NSString stringWithUTF8String:productName];
            return [cache readSingle:name eventType:eventType value:outValue] ? true : false;
        }
    }
}

void stat_hid_reset(void) {
    @autoreleasepool {
        @synchronized(stat_hid_lock()) {
            for (StatHIDCache *cache in gCaches.allValues) {
                [cache reset];
            }
        }
    }
}
