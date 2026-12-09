enum BuildEdition {
    #if BEATBLOCKS_MAC_APP_STORE
    static let isMacAppStore = true
    #else
    static let isMacAppStore = false
    #endif

    #if BEATBLOCKS_LITE
    static let isPro = false
    static let productName = "BeatBlocks Studio Lite"
    #else
    static let isPro = true
    static let productName = "BeatBlocks Studio PRO"
    #endif
}
