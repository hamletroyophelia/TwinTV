import Observation
import Synchronization
import Testing
@testable import TwinTV

/// 文字大小设置。改的是全局状态，串行执行，每个测试结束时恢复标准档。
@Suite(.serialized) struct TextScaleTests {
    @Test func 标准档不缩放() {
        #expect(TwinTextSize.standard.scale == 1)
    }

    @Test func 档位越大文字越大() {
        let scales = TwinTextSize.allCases.map(\.scale)
        #expect(scales == scales.sorted())
        #expect(Set(scales).count == TwinTextSize.allCases.count)
    }

    @Test func 认不出的设置值按标准档() {
        #expect(TwinTextSize(setting: "不存在的档位") == .standard)
        #expect(TwinTextSize(setting: nil) == .standard)
        #expect(TwinTextSize(setting: "large") == .large)
    }

    @Test func 字号阶梯跟随当前档位() {
        defer { TwinTextScale.set(.standard) }
        TwinTextScale.set(.standard)
        #expect(TwinFont.Size.body == 13)
        TwinTextScale.set(.large)
        // 浮点乘法：用容差比较，不用精确相等。
        #expect(abs(Double(TwinFont.Size.body) - 13 * TwinTextSize.large.scale) < 1e-9)
        #expect(abs(Double(TwinFont.Size.caption) - 11 * TwinTextSize.large.scale) < 1e-9)
        TwinTextScale.set(.small)
        #expect(TwinFont.Size.body < 13)
    }

    @Test func 保存的设置值会真正套用到缩放上() {
        // 界面重建前只会调用这一个入口；它没生效，改了设置文字也不会变。
        defer { TwinTextScale.set(.standard) }
        TwinTextScale.apply(setting: "large")
        #expect(TwinTextScale.current == TwinTextSize.large.scale)
        TwinTextScale.apply(setting: "xlarge")
        #expect(TwinTextScale.current == TwinTextSize.xlarge.scale)
        TwinTextScale.apply(setting: "看不懂的值")
        #expect(TwinTextScale.current == 1)
    }

    @Test func 最大档不超过固定高度的控件能容纳的范围() {
        // 标签栏、胶囊等控件的高度是固定的；放大超过 15% 文字会被裁掉。
        #expect((TwinTextSize.allCases.map(\.scale).max() ?? 1) <= 1.15)
    }

    @Test func 改文字大小通过Observation通知读取TwinFont的视图() {
        defer { TwinTextScale.set(.standard) }
        TwinTextScale.set(.standard)

        let notified = Mutex(false)
        withObservationTracking {
            _ = TwinFont.Size.body
        } onChange: {
            notified.withLock { $0 = true }
        }
        TwinTextScale.apply(setting: TwinTextSize.large.rawValue)
        #expect(notified.withLock { $0 })
        #expect(abs(Double(TwinFont.Size.body) - 13 * TwinTextSize.large.scale) < 1e-9)
    }

    @Test func 并发读写缩放状态不崩溃() async {
        defer { TwinTextScale.set(.standard) }
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    TwinTextScale.set(i.isMultiple(of: 2) ? .large : .small)
                    _ = TwinTextScale.current
                }
            }
        }
        #expect(TwinTextScale.current > 0)
    }
}
