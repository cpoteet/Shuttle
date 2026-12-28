/// An agent's logo as SVG text, drawn in one color.
public struct EngineLogo: Sendable, Equatable {
    public let svg: String

    public init(svg: String) { self.svg = svg }
}
