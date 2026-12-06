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

// MARK: - VirtualMedia (raw sub 7), byte layouts from docs/virtual-media.md
func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
var vm = VirtualMedia()
let helloHead: [UInt8] = [0, 7, 7, 0, 0, 0xFF] + be(0) + be(2)
let helloName: [UInt8] = Array("Java Client".utf8) + [UInt8](repeating: 0, count: 21)
assert(vm.hello() == helloHead + helloName)
assert(vm.mount(sectors: 450) == nil, "mount before the client id is known")

let noRead: (Int, Int) -> [UInt8] = { _, _ in [] }
assert(vm.handle([0, 7, 9, 3, 0x2d, 0], read: noRead).isEmpty)            // config: dongle 3
let clientMsg: [UInt8] = [0, 7, 7, 1, 0, 0xFF] + be(0x8155_27bc)
assert(vm.handle(clientMsg, read: noRead).isEmpty)  // client id
var mountMsg: [UInt8] = [0, 7, 8, 0, 0, 0] + be(0) + be(0x8155_27bc)
mountMsg += be(2048) + be(450) + be(0)
mountMsg += Array("Mount Item".utf8) + [0]
assert(vm.mount(sectors: 450) == mountMsg)
assert(vm.state == .mounting)

// device assigns resource id -> mount request (cmd 5) for that id, read-only
let assigned: [UInt8] = [0, 7, 8, 1, 0, 0] + be(0x8155_2e10)
let mountReq: [UInt8] = [0, 7, 5, 3, 0, 1] + be(0x8155_2e10) + be(0)
assert(vm.handle(assigned, read: noRead) == [mountReq])
assert(vm.state == .mounted)

// read request: 2 sectors from sector 5 -> 4096 bytes in 512-byte chunks, params echoed
var asked: (Int, Int)?
let readReq: [UInt8] = [0, 7, 1, 1, 0, 17] + be(0x8155_2e10) + be(5) + be(2)
let replies = vm.handle(readReq, read: { s, c in asked = (s, c); return [UInt8](repeating: 0xAB, count: c * 2048) })
assert(asked! == (5, 2))
let replyHead: [UInt8] = [0, 7, 2, 1, 0, 17] + be(0x8155_2e10)
assert(replies.count == 8 && replies.allSatisfy { $0.count == 522 && Array($0.prefix(10)) == replyHead })

// short read at the end of the image is zero-padded to the requested length
let tailReq: [UInt8] = [0, 7, 1, 1, 0, 1] + be(0x8155_2e10) + be(449) + be(1)
let tail = vm.handle(tailReq, read: { _, _ in [1, 2, 3] })
assert(tail.count == 4 && tail[0][10..<13] == [1, 2, 3] && tail[0][13] == 0)

assert(vm.unmount() == [0, 7, 6, 3, 0, 0])
assert(vm.state == .idle)
let lateReq: [UInt8] = [0, 7, 1, 1, 0, 1] + be(0x8155_2e10) + be(0) + be(1)
assert(vm.handle(lateReq, read: noRead).isEmpty, "no reads after unmount")
print("VirtualMedia: ok")
