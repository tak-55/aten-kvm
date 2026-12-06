// Self-check for DeviceInfo parsing. Run with: make test
// Sample list: id 34 (mouse homing) = 1, id 31 (+3 extra), id 50 firmware 1.0.0/93, id 51 build date 19-06-21(+1), id 52 (+1), end.
let caps: [UInt8] = [15, 1, 34, 1, 31, 0, 9, 9, 9, 50, 1, 0, 0, 93, 51, 19, 6, 21, 0, 52, 2, 3, 0, 0]
let d = DeviceInfo(capabilities: caps[...])
assert(d.canHomeMouse)
assert(d.firmware == "V1.0.093", d.firmware ?? "nil")
assert(d.buildDate == "20190621", d.buildDate ?? "nil")

let none = DeviceInfo(capabilities: [34, 0, 0, 0][...])
assert(!none.canHomeMouse && none.firmware == nil && none.buildDate == nil)

// Truncated payload must not crash.
_ = DeviceInfo(capabilities: [50, 1, 0][...])
print("DeviceInfo: ok")
