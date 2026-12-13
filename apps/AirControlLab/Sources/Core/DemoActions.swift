import Foundation

/// A choice the palm-up menu (or a toolbar) offers for the visible demo.
struct MenuItem: Identifiable, Equatable {
    let id: String
    let title: String
    /// SF Symbol name.
    let symbol: String
}

/// What every demo offers to the shell: a reset (toolbar button, the R key, the palm-up menu) and up to six
/// choices of its own for the palm-up menu. The shell adds "Reset" itself; do not list it in `menuItems`.
@MainActor protocol DemoActions: AnyObject {
    /// Put the demo back in its starting state.
    func reset()
    var menuItems: [MenuItem] { get }
    func perform(_ item: MenuItem)
    /// Let go of whatever the hands hold, without it counting as a release (nothing is thrown, clicked or
    /// scored). The shell calls it when the demo stops receiving input: another screen is shown, the source
    /// changes, a replay seeks or loops.
    func cancelInteraction()
}

extension DemoActions {
    var menuItems: [MenuItem] { [] }
    func perform(_ item: MenuItem) {}
    func cancelInteraction() {}
}
