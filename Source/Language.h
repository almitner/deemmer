#pragma once
#import <Foundation/Foundation.h>

// Use only the first preferred language, even when Russian is a secondary choice.
static inline NSString *DisplayText(NSString *english, NSString *russian) {
    NSString *language = NSLocale.preferredLanguages.firstObject;
    NSString *code = language ? [NSLocale componentsFromLocaleIdentifier:language][NSLocaleLanguageCode] : nil;
    return [code isEqualToString:@"ru"] ? russian : english;
}
