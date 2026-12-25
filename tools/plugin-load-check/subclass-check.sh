#!/bin/bash
# A runtime-created subclass can miss recursion in Swift's super.init dispatch.
# Link an actual Objective-C subclass against the viewer source in both modes.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
mkdir -p "$root/local-validation"
tmp="$(mktemp -d "$root/local-validation/subclass-check.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

xcrun clang -x objective-c -fobjc-arc -c - -o "$tmp/client.o" <<'OBJC'
#import <AppKit/AppKit.h>

@interface CPRClusterView : NSView
@property (strong) NSView *mainView;
- (void)_updateClusterViewFrames;
@end
@interface ClientClusterView : CPRClusterView
@end
@implementation ClientClusterView
- (instancetype)initWithFrame:(NSRect)frame {
    return [super initWithFrame:frame];
}
@end

@interface ExternalLayout : CPRClusterView
@end
@implementation ExternalLayout
- (void)_updateClusterViewFrames {
    // A client with its panorama in a separate container owns that layout.
    self.mainView.frame = NSMakeRect(0, 0, 1228, 419);
}
@end

int main(void) {
    @autoreleasepool {
        NSRect frame = NSMakeRect(1, 2, 333, 444);
        ClientClusterView *view = [[ClientClusterView alloc] initWithFrame:frame];
        if (view.class != ClientClusterView.class || !NSEqualRects(view.frame, frame)) return 1;
        view.mainView = [[NSView alloc] initWithFrame:NSZeroRect];
        view.frame = NSMakeRect(1, 2, 400, 300);
        if (!NSEqualRects(view.mainView.frame, NSMakeRect(0, 0, 300, 300))) return 2;
        ExternalLayout *custom = [[ExternalLayout alloc] initWithFrame:frame];
        custom.mainView = [[NSView alloc] initWithFrame:NSZeroRect];
        NSRect expected = NSMakeRect(0, 0, 1228, 419);
        if (!NSEqualRects(custom.mainView.frame, expected)) return 3;
        custom.frame = NSMakeRect(0, 0, 663, 838);
        if (!NSEqualRects(custom.mainView.frame, expected)) return 4;
        NSView *container = [[NSView alloc] initWithFrame:expected];
        [container addSubview:view.mainView];
        view.mainView.frame = expected;
        view.mainView.translatesAutoresizingMaskIntoConstraints = NO;
        view.frame = NSMakeRect(0, 0, 663, 838);
        if (!NSEqualRects(view.mainView.frame, expected) || view.mainView.translatesAutoresizingMaskIntoConstraints)
            return 5;
        [view addSubview:view.mainView];
        view.frame = NSMakeRect(0, 0, 400, 300);
        return NSEqualRects(view.mainView.frame, NSMakeRect(0, 0, 300, 300)) ? 0 : 6;
    }
}
OBJC

cat >"$tmp/Transfer.swift" <<'SWIFT'
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

@main
struct Transfer {
    @MainActor static func main() {
        let retained = CPRClusterView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
        let moved = NSHashTable<NSView>.weakObjects()
        autoreleasepool {
            let split = NSView()
            split.addSubview(retained)
            let replacement = NSView()
            let views = (0..<4).map { _ in NSView() }
            for view in views {
                retained.addSubview(view)
                moved.add(view)
            }
            retained.mainView = views[0]
            retained.topView = views[1]
            retained.middleView = views[2]
            retained.bottomView = views[3]
            @MainActor func close() {
                retained.disconnectMovedViews(panorama: views[0], top: views[1], middle: views[2], bottom: views[3])
            }
            replacement.addSubview(views[0])
            close()
            precondition(retained.mainView === views[0], "The original layout is still attached")
            retained.removeFromSuperview()
            for view in views[1...2] { replacement.addSubview(view) }
            let other = NSView()
            retained.middleView = other
            views[1].frame = NSRect(x: 22, y: 17, width: 900, height: 500)
            close()
            precondition(retained.mainView == nil && retained.topView == nil)
            precondition(retained.middleView === other && retained.bottomView === views[3])
            precondition(views[1].frame.width == 900, "The old cluster resized a transferred view")
            retained.middleView = views[2]
            replacement.addSubview(views[3])
            close()
            close()
            precondition(retained.middleView == nil && retained.bottomView == nil)
            withExtendedLifetime(views) { precondition(moved.allObjects.count == 4) }
        }
        withExtendedLifetime(retained) {
            precondition(moved.allObjects.isEmpty, "A detached layout kept a transferred view")
        }
    }
}
SWIFT

for mode in -Onone -O; do
    xcrun swiftc -swift-version 5 "$mode" -parse-as-library \
        "$root/Horos/Sources/CPRClusterView.swift" "$tmp/client.o" -o "$tmp/check"
    "$tmp/check"
    echo "CPRClusterView Objective-C subclass passed ($mode)"
    xcrun swiftc -swift-version 5 "$mode" -parse-as-library \
        "$root/Horos/Sources/CPRClusterView.swift" "$tmp/Transfer.swift" -o "$tmp/transfer"
    "$tmp/transfer"
    echo "CPRClusterView outlet transfer passed ($mode)"
done
