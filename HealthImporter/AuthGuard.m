#import "AuthGuard.h"

@implementation AuthGuard
+ (BOOL)tryRequestAuthorization:(HKHealthStore *)store
                     shareTypes:(NSSet<HKObjectType *> *)shareTypes
                      readTypes:(NSSet<HKObjectType *> *)readTypes
                     completion:(void (^)(BOOL, NSError *))completion {
    @try {
        [store requestAuthorizationToShareTypes:shareTypes
                                      readTypes:readTypes
                                     completion:completion];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
@end
