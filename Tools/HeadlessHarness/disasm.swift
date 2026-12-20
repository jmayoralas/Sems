import Foundation
@testable import SemsCore
import JMZeta80

let args = CommandLine.arguments
guard args.count >= 3 else { exit(2) }
let mem = [UInt8](try Data(contentsOf: URL(fileURLWithPath: args[1])))
let start = UInt16(args[2], radix: 16)!
let end = args.count > 3 ? UInt16(args[3], radix: 16)! : start &+ 0x200
let clock = Clock()
let screen = VmScreen(zoomFactor: 1)
let bus = Bus16(clock: clock, screen: screen)
let ram = Ram(base_address: 0, block_size: 0x10000)
ram.buffer = mem
bus.addBusComponent(ram)
let disasm = Disassembler(dataBus: bus)
var pc = start
while pc < end {
    disasm.org(pc)
    let inst = disasm.next()
    print(String(format: "%04X: %-11@ %@", pc, inst.dump() as NSString, inst.toString() as NSString))
    pc = disasm.pc
}
