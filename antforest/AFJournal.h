#import <UIKit/UIKit.h>
@interface AFJournal : NSObject
+ (void)append:(NSString *)message;
+ (void)append:(NSString *)message task:(NSString *)task account:(NSString *)account;
+ (void)clear;
+ (NSString *)day:(NSInteger)offset;
+ (NSString *)keyForAccount:(NSString *)account target:(NSString *)target;
+ (NSString *)reserve:(NSString *)key day:(NSString *)day slot:(NSInteger)slot;
+ (BOOL)finish:(NSString *)key day:(NSString *)day slot:(NSInteger)slot state:(NSString *)state;
+ (UIViewController *)viewerWithHeader:(NSString *)header;
@end
