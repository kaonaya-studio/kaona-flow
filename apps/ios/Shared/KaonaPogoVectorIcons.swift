import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

// Icons of the keyboard's game search chips.
//
// This public version draws nothing. A build that has its own icons keeps them in `apps/ios/Private/`
// (ignored by git); `generate_xcodeproj.py` compiles that file in place of this one.

public struct KaonaPogoIconKind: RawRepresentable, Codable, Equatable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

#if canImport(SwiftUI)
public struct KaonaPogoVectorIconView: View {
    public let kind: KaonaPogoIconKind
    public var size: CGFloat = 15

    public init(kind: KaonaPogoIconKind, size: CGFloat = 15) {
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        Color.clear.frame(width: size, height: size)
    }
}
#endif
