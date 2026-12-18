import SwiftUI

/// Drop-in replacement for `@State`.
///
/// In current SDKs `@State` resolves to a compiler macro whose plugin (`SwiftUIMacros`) ships with
/// Xcode rather than with the Command Line Tools, so writing `@State` fails to build in a
/// toolchain-only environment. `SwiftUI.State` itself is still an ordinary property wrapper, so
/// wrapping it keeps identical semantics — SwiftUI discovers it by walking the view's stored
/// `DynamicProperty` values — while avoiding the macro expansion entirely.
@propertyWrapper
struct ViewState<Value>: DynamicProperty {
    private var storage: State<Value>

    init(wrappedValue: Value) {
        storage = State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> {
        storage.projectedValue
    }

    mutating func update() {
        storage.update()
    }
}
