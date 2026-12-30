/// Which of the two builds this is. The compiler decides it: `build.sh --release` sets
/// WOLFMUX_RELEASE, and then the code of the trial build is not in the program at all.
enum BuildMode {
    /// release.sh looks for these texts in the program, to refuse an app that was built the other
    /// way. Longer than 15 bytes, because Swift hides shorter texts inside the code. The menu bar
    /// carries it, so the compiler keeps it.
    #if WOLFMUX_RELEASE
    static let marker = "wolfmux-map-build=release"
    #else
    static let marker = "wolfmux-map-build=trial"
    #endif
}
