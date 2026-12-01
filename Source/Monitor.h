#pragma once
#import <Foundation/Foundation.h>
#import "Protocol.h"

@interface ExternalMonitor : NSObject
@property(readonly) uint64_t routeID;
@property(readonly, getter=isProjector) BOOL projector;
@property(readonly, copy) NSString *name;
- (BOOL)matchesMonitor:(ExternalMonitor *)other;
- (NSString *)readLevel:(Luminance *)level polling:(BOOL)polling current:(BOOL (^)(void))current;
- (NSString *)setPercent:(unsigned)percent maximum:(uint16_t)maximum level:(Luminance *)level current:(BOOL (^)(void))current;
@end

NSArray<ExternalMonitor *> *FindExternalMonitors(NSString **error);
