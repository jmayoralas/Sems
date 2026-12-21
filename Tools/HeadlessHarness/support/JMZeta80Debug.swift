import Foundation

public struct InternalDebugStatus {
    public var iff1: Bool
    public var iff2: Bool
    public var int_mode: Int
    public var halted: Bool
    public var pending_execution: Bool
}

extension Cpu {
    public func getDebugStatus() -> InternalDebugStatus {
        return InternalDebugStatus(
            iff1: interrupt_status.IFF1,
            iff2: interrupt_status.IFF2,
            int_mode: interrupt_status.int_mode,
            halted: halted,
            pending_execution: interrupt_status.pending_execution
        )
    }
}
