import Foundation

/// Enumerate linearized register/unregister pairs interleaved with two cancels.
enum CancellationProperties {
    static func verify() -> Bool {
        let parent = ConversionCancellation.current
        let outer = ConversionCancellation(), inner = ConversionCancellation()
        inner.cancel()
        // 嵌套操作恢复外层令牌，包括显式移除和抛出取消错误两条路径。
        let isolated = ConversionCancellation.withCurrent(outer) {
            guard ConversionCancellation.current === outer,
                  ConversionCancellation.withCurrent(nil, perform: { ConversionCancellation.current == nil }),
                  ConversionCancellation.current === outer else { return false }
            do {
                try ConversionCancellation.withCurrent(inner) { try ConversionCancellation.current?.check() }
                return false
            } catch is CancellationError {
                return ConversionCancellation.current === outer && !outer.isCancelled
            } catch { return false }
        }
        guard isolated && ConversionCancellation.current === parent else { return false }
        var checked = 0
        for count in 0...3 {
            // +i registers, −i unregisters, 0 cancels. Handler identities matter.
            func replay(_ steps: [Int]) -> Bool {
                let token = ConversionCancellation()
                var ids: [Int: UUID] = [:]
                var calls = [Int](repeating: 0, count: count + 1)
                let firstCancel = steps.firstIndex(of: 0)!
                for (index, step) in steps.enumerated() {
                    if step == 0 { token.cancel() }
                    else if step > 0 {
                        ids[step] = token.registerProcess { calls[step] += 1 }
                        if (ids[step] == nil) != (index > firstCancel) { return false }
                    } else { token.unregisterProcess(ids[-step]) }
                    guard token.isCancelled == (index >= firstCancel) else { return false }
                    for id in 1..<(count + 1) {
                        let registered = steps.firstIndex(of: id)!
                        let removed = steps.firstIndex(of: -id)!
                        let expected = firstCancel < removed && index >= max(firstCancel, registered)
                        guard calls[id] == (expected ? 1 : 0) else { return false }
                    }
                }
                checked += 1
                return true
            }
            func visit(_ steps: [Int], _ pending: [Int], cancels: Int) -> Bool {
                if pending.isEmpty && cancels == 0 {
                    if replay(steps) { return true }
                    print("FAIL cancellation trace \(steps)")
                    return false
                }
                if cancels > 0 && !visit(steps + [0], pending, cancels: cancels - 1) { return false }
                for event in pending {
                    var next = pending.filter { $0 != event }
                    if event > 0 { next.append(-event) }
                    if !visit(steps + [event], next, cancels: cancels) { return false }
                }
                return true
            }
            if !visit([], Array(1..<(count + 1)), cancels: 2) { return false }
        }
        print("Cancellation traces checked \(checked)")
        return checked == 2617
    }
}
