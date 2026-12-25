/// Picks the variant to play for a playback policy — the pure half of
/// `VideoLibrary.bestVariantURL`, separated so it can be tested.
enum VariantSelection {
    /// The variant to play, or nil for the original file.
    ///
    /// `full` plays a variant only when one matches the source frame rate (Battery
    /// Saver's downscaled full-rate tier) — the optimizer skips the full-FPS tier
    /// when it isn't downscaling, so the top variant can be a half-rate tier and
    /// full policy must fall back to the original file. `reduced` picks the highest
    /// tier below the source rate, `minimal` the lowest. `paused` and an empty
    /// variant list resolve to the original.
    static func variant(
        for policy: PlaybackPolicy,
        sourceIsHDR: Bool?,
        sourceFPS: Int,
        variants: [VideoVariant],
        maxFPS: Int? = nil,
    ) -> VideoVariant? {
        tier(
            for: policy,
            sourceFPS: sourceFPS,
            tiers: variants.filter { $0.supports(sourceIsHDR: sourceIsHDR) },
            fps: \.fps,
            maxFPS: maxFPS,
        )
    }

    static func tier<T>(
        for policy: PlaybackPolicy,
        sourceFPS: Int,
        tiers: [T],
        fps: KeyPath<T, Int>,
        maxFPS: Int? = nil,
    ) -> T? {
        let sorted = tiers.filter { $0[keyPath: fps] > 0 }.sorted { $0[keyPath: fps] > $1[keyPath: fps] }
        let eligible = maxFPS.map { limit in sorted.filter { $0[keyPath: fps] <= limit } } ?? sorted
        let effectiveSource = maxFPS.map { min(sourceFPS, $0) } ?? sourceFPS

        switch policy {
        case .paused:
            return nil
        case .full:
            if let limit = maxFPS, sourceFPS > limit {
                return eligible.first ?? sorted.last { $0[keyPath: fps] < sourceFPS }
            }
            guard let top = eligible.first, top[keyPath: fps] >= sourceFPS else { return nil }
            return top
        case .reduced:
            return eligible.first { $0[keyPath: fps] < effectiveSource } ?? eligible.last ?? sorted.last
        case .minimal:
            return eligible.last ?? sorted.last
        }
    }
}
