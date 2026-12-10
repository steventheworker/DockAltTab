import Cocoa
import Darwin

// Preserve the operator's hotkey settings around the real application's termination delegates.
let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)!
let query = unsafeBitCast(dlsym(library, "CGSIsSymbolicHotKeyEnabled")!, to: (@convention(c) (Int32) -> Bool).self)
let set = unsafeBitCast(dlsym(library, "CGSSetSymbolicHotKeyEnabled")!, to: (@convention(c) (Int32, Bool) -> Int32).self)
let path = URL(fileURLWithPath: CommandLine.arguments[2])
if CommandLine.arguments[1] == "save" {
    let state = Dictionary(uniqueKeysWithValues: [1, 2, 6].map { (String($0), query(Int32($0))) })
    try JSONSerialization.data(withJSONObject: state).write(to: path)
} else {
    let state = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Bool]
    for (id, enabled) in state { precondition(set(Int32(id)!, enabled) == 0) }
}
