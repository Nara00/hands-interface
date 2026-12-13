import Foundation

// Every demo offers Reset (toolbar button, the R key, the palm-up menu) through `DemoActions`.

extension ObjectDemo: DemoActions {}
extension PhysicsDemo: DemoActions {}
extension BoardDemo: DemoActions {}
extension TargetsDemo: DemoActions {}
extension PaintDemo: DemoActions {
    func reset() { clear() }
}
