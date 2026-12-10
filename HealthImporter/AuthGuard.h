#import <Foundation/Foundation.h>
#import <HealthKit/HealthKit.h>

NS_ASSUME_NONNULL_BEGIN

/// requestAuthorizationToShareTypes throws an NSException synchronously
/// when the set contains a type Apple reserves for the system, and Swift
/// cannot catch NSExceptions. This wrapper performs the call inside
/// @try/@catch: it returns YES when the call was accepted (the completion
/// will fire) and NO when it threw, so the caller can bisect the type set
/// and exclude the offending types instead of crashing.
@interface AuthGuard : NSObject
+ (BOOL)tryRequestAuthorization:(HKHealthStore *)store
                     shareTypes:(nullable NSSet<HKObjectType *> *)shareTypes
                      readTypes:(nullable NSSet<HKObjectType *> *)readTypes
                     completion:(void (^)(BOOL success, NSError * _Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
