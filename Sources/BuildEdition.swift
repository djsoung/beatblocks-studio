enum BuildEdition {
    #if BEATBLOCKS_LITE
    static let isPro = false
    static let productName = "BeatBlocks Studio Lite"
    #else
    static let isPro = true
    static let productName = "BeatBlocks Studio PRO"
    #endif
}
