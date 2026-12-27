import Foundation
import Testing
@testable import notwindows

/// Loads the library that goes into Wine programs into a stand-in for one.
struct DockIconsTests {
    /// The parts of AppKit and Wine's Mac driver that the library touches, without a screen or a Dock. Its arguments are
    /// what happens to it, and it prints where that leaves its Dock icon.
    static let program = #"""
    #import <Foundation/Foundation.h>
    #import <Security/AuthSession.h>

    @interface NSApplication : NSObject
    @property (readonly) NSInteger activationPolicy;
    @property BOOL isActive, isHidden;
    @property (retain) NSArray *windows;
    @end
    @implementation NSApplication
    + (instancetype)sharedApplication { static NSApplication *app; if (!app) app = [self new]; return app; }
    - (BOOL)setActivationPolicy:(NSInteger)policy { _activationPolicy = policy; return YES; }
    @end

    @interface WineWindow : NSObject
    @property BOOL isVisible, isMiniaturized;
    @end
    @implementation WineWindow
    - (void)doOrderOut { self.isVisible = NO; }
    @end

    @interface WineApplicationController : NSObject
    @end
    @implementation WineApplicationController
    #ifdef OLDER
    - (void)transformProcessToForeground {
    #else
    - (void)transformProcessToForeground:(BOOL)activates {
    #endif
        NSApplication *app = [NSApplication sharedApplication];
        if (app.activationPolicy != 0) { puts("jumped in front"); [app setActivationPolicy:0]; }
    }
    @end

    int main(int count, char **steps) {
        @autoreleasepool {
            NSApplication *app = [NSApplication sharedApplication];
            WineWindow *window = [WineWindow new], *other = [WineWindow new];
            WineApplicationController *controller = [WineApplicationController new];
            app.windows = @[[NSObject new], window, other];
            window.isVisible = YES;
            // The first thing Wine's Mac driver does.
            SessionAttributeBits attributes;
            SessionGetInfo(callerSecuritySession, NULL, &attributes);
            for (int i = 1; i < count; i++) {
                NSString *step = @(steps[i]);
                if ([step isEqual:@"hide"]) [window doOrderOut];
                if ([step isEqual:@"other"]) other.isVisible = YES;
                if ([step isEqual:@"minimise"]) { window.isVisible = NO; window.isMiniaturized = YES; }
                if ([step isEqual:@"front"]) app.isActive = YES;
                if ([step isEqual:@"cmd-h"]) app.isHidden = YES;
                if ([step isEqual:@"away"]) { app.isActive = NO; [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationDidResignActiveNotification" object:app]; }
                if ([step isEqual:@"show"]) {
    #ifdef OLDER
                    [controller transformProcessToForeground];
    #else
                    [controller transformProcessToForeground:YES];
    #endif
                    window.isVisible = YES;
                }
                if ([step isEqual:@"moment"]) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
                if ([step isEqual:@"wait"]) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.3]];
                if ([step isEqual:@"look"]) puts(app.activationPolicy == 0 ? "icon" : "no icon");
            }
        }
    }
    """#

    static let built = Task {
        let folder = try temporaryFolder(), clang = URL(fileURLWithPath: "/usr/bin/clang")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/notwindows-dock-icons/DockIcons.m")
        let library = folder.appendingPathComponent("dockicons.dylib")
        _ = try await ProcessRunner.output(clang, ["-dynamiclib", "-lobjc", "-framework", "CoreFoundation", "-framework", "Security", "-o", library.path, source.path])
        let program = try makeFile("program.m", in: folder, contents: Data(Self.program.utf8))
        for (name, flags) in [("newer", []), ("older", ["-DOLDER"])] {
            _ = try await ProcessRunner.output(clang, flags + ["-framework", "Foundation", "-framework", "Security", "-o", folder.appendingPathComponent(name).path, program.path])
        }
        return folder
    }

    func run(_ steps: String, program: String = "newer") async throws -> [String] {
        let folder = try await Self.built.value
        return try await ProcessRunner.output(folder.appendingPathComponent(program), steps.split(separator: " ").map(String.init),
                                              environment: ["DYLD_INSERT_LIBRARIES": folder.appendingPathComponent("dockicons.dylib").path], timeout: 20)
            .split(separator: "\n").map(String.init)
    }

    @Test(arguments: [
        // The last window is gone.
        ("hide look wait look", ["icon", "no icon"]),
        // It's in front, perhaps between two windows, until something else is.
        ("front hide wait look away wait look", ["icon", "no icon"]),
        // The Dock is the way back to these.
        ("minimise away wait look", ["icon"]),
        ("cmd-h hide wait look", ["icon"]),
        ("other hide wait look", ["icon"]),
        // Another window follows soon.
        ("hide moment look show wait look", ["icon", "icon"]),
        // Back again, without taking the front.
        ("hide wait look show look wait look", ["no icon", "icon", "icon"]),
    ])
    func followsTheWindows(steps: String, result: [String]) async throws {
        #expect(try await run(steps) == result)
    }

    @Test func worksInOlderWine() async throws {
        #expect(try await run("hide wait look show look", program: "older") == ["no icon", "icon"])
    }

    @Test func installsOutsideTheApp() throws {
        let folder = try temporaryFolder(), tools = folder.appendingPathComponent("Tools")
        func number(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int }
        let source = try makeFile("App/dockicons.dylib", in: folder, contents: Data("one".utf8))
        let installed = try DockIcons.install(source, in: tools)
        #expect(installed.path == tools.path + "/dockicons.dylib")
        let first = try number(installed)
        #expect(try number(DockIcons.install(source, in: tools)) == first)
        // A newer one takes its place as a file of its own, because running programs still use the old one.
        try Data("two".utf8).write(to: source)
        #expect(try number(DockIcons.install(source, in: tools)) != first)
        #expect(try Data(contentsOf: installed) == Data("two".utf8))
    }
}
