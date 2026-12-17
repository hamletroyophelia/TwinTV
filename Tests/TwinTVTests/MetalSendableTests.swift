import Foundation
import Testing
@testable import TwinTV

struct MetalSendableTests {
    @Test func 测光槽支持跨线程写入且在持有者释放后安全弱引用() async {
        var slot: HDRMeasurementSlot? = HDRMeasurementSlot()
        weak let weakSlot = slot
        let meta = HDRSceneMetadata(minPQ: 0.05, avgPQ: 0.35, maxPQ: 0.85)
        await Task.detached { [weak slot] in
            slot?.store(meta)
        }.value
        #expect(slot?.latest == meta)

        // 释放渲染器后，在途 GPU 回调的 weak 引用为 nil，不会访问已释放对象（Review Focus #3）
        slot = nil
        #expect(weakSlot == nil)
    }
}
