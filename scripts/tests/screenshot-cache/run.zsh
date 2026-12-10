#!/bin/zsh
set -euo pipefail
root=${0:A:h:h:h:h}
out=${1:-$(mktemp -d /tmp/dockalttab-cache-tests.XXXXXX)}
mkdir -p "$out"
ruby - "$root" "$out" <<'RUBY'
root, out = ARGV
capture = File.read(File.join(root, 'src/logic/events/WindowCaptureEvents.swift'))
source = capture.split("\nclass WindowCaptureScreenshotsPrivateApi").first
source += "\n" + capture[capture.index('class ActiveWindowCaptures')..-1]
source += <<~SWIFT

@available(macOS 14.0, *)
extension WindowCaptureScreenshots {
    static func testReplace(_ windows: [SCWindow]) { replaceCachedWindows(windows) }
    static func testSnapshot() -> [CGWindowID: SCWindow] { cachedWindowsSnapshot() }
    static func testClassify(_ ids: [CGWindowID]) -> ([SCWindow], [CGWindowID]) { sortCachedAndNotCached(ids) }
}
SWIFT
File.write(File.join(out, 'capture.swift'), source)
queue = File.read(File.join(root, 'src/logic/BackgroundWork.swift'))
File.write(File.join(out, 'queue.swift'), "import Foundation\n" + queue[queue.index('class LabeledOperationQueue')..-1])
RUBY
swiftc -swift-version 5 -g -Onone -sanitize=thread "$out/capture.swift" "$out/queue.swift" "$root/scripts/tests/screenshot-cache/Support.swift" -o "$out/cache-tsan" > "$out/build-tsan.log" 2>&1
swiftc -swift-version 5 -g -O "$out/capture.swift" "$out/queue.swift" "$root/scripts/tests/screenshot-cache/Support.swift" -o "$out/cache-opt" > "$out/build-opt.log" 2>&1
for iteration in {1..5}; do
    TSAN_OPTIONS='halt_on_error=1:abort_on_error=1' "$out/cache-tsan" cache 300 > "$out/tsan-$iteration.log" 2>&1
    "$out/cache-opt" cache 300 > "$out/opt-$iteration.log" 2>&1
done
TSAN_OPTIONS='halt_on_error=1:abort_on_error=1' "$out/cache-tsan" serial 300 > "$out/serial.log" 2>&1
print "PASS: five TSan and five optimized concurrent runs, plus serial control; logs: $out"
