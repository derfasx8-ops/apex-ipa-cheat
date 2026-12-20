#import <Foundation/Foundation.h>
#import "overlay.h"

__attribute__((constructor))
static void ApexCheatInit() {
    // esperar a que UIKit este listo
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [[ApexOverlay shared] show];
    });
}
