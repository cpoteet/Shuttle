public struct SessionStats: Sendable, Equatable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheCreationTokens: Int
    public var cacheReadTokens: Int
    public var activeMs: Int
    /// False once any turn's token counts were unreadable; the counts then cover only the readable turns.
    public var tokensKnown: Bool
    public var linesAdded: Int
    public var linesRemoved: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheCreationTokens: Int = 0,
                cacheReadTokens: Int = 0, activeMs: Int = 0, tokensKnown: Bool = true, linesAdded: Int = 0,
                linesRemoved: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.activeMs = activeMs
        self.tokensKnown = tokensKnown
        self.linesAdded = linesAdded
        self.linesRemoved = linesRemoved
    }

    public var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }

    /// `cacheRead / (input + cacheCreation + cacheRead)`; nil when that sum is 0.
    public var cacheHitFraction: Double? {
        let prompt = inputTokens + cacheCreationTokens + cacheReadTokens
        guard prompt > 0 else { return nil }
        return Double(cacheReadTokens) / Double(prompt)
    }
}
