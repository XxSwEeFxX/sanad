#import "SanadNames.h"

@implementation SanadNames

+ (NSDictionary<NSString *, NSString *> *)table {
    static NSDictionary *table = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = @{
            @"net.whatsapp.WhatsApp" : @"واتساب",
            @"com.facebook.Facebook" : @"فيسبوك",
            @"com.burbn.instagram" : @"انستقرام",
            @"ph.telegra.Telegraph" : @"تليجرام",
            @"com.google.ios.youtube" : @"يوتيوب",
            @"com.atebits.Tweetie2" : @"تويتر",
            @"com.apple.mobilesafari" : @"سفاري",
            @"com.apple.Preferences" : @"الإعدادات",
            @"com.apple.MobileSMS" : @"الرسايل",
            @"com.apple.camera" : @"الكاميرا",
            @"com.apple.Maps" : @"الخرايط",
            @"com.apple.mobilenotes" : @"الملاحظات",
            @"com.apple.calculator" : @"الحاسبة",
            @"com.apple.mobiletimer" : @"الساعة",
            @"com.apple.Music" : @"الموسيقى",
            @"com.apple.springboard" : @"الشاشة الرئيسية",
            @"com.apple.Spotlight" : @"البحث",
            @"com.apple.InCallService" : @"مكالمة",
            @"xyz.willy.Zebra" : @"Zebra",
            @"org.coolstar.SileoStore" : @"Sileo",
            @"com.opa334.Dopamine-roothide" : @"Dopamine",
            @"com.opa334.TrollStore" : @"TrollStore",
        };
    });
    return table;
}

+ (NSString *)arabicNameForBundle:(NSString *)bundleId {
    if (!bundleId.length) return nil;
    return [self table][bundleId];
}

@end
