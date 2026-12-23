import Testing
@testable import FilmPhysics

/// The settings show what a camera delivers, not what an iPhone Pro would.
struct CaptureCapabilitiesTests {
    let mini6 = CaptureCapabilities(proRAW: false, bayer: true, maxWidth: 4032, maxHeight: 3024,
                                    standardWidth: 4032, standardHeight: 3024)
    let pro = CaptureCapabilities(proRAW: true, bayer: true, maxWidth: 8064, maxHeight: 6048,
                                  standardWidth: 4032, standardHeight: 3024)

    @Test func iPadMiniOffersOnlyWhatItHas() {
        #expect(mini6.modes == [.bayer])
        #expect(mini6.effective(.proRAWMax) == .bayer)
        #expect(mini6.label(.bayer) == "Bayer RAW 12 MP")
        #expect(!mini6.explanation.contains("48"))
        #expect(mini6.longEdge(.proRAWMax) == 4032)
    }

    @Test func proPhoneKeepsAllModes() {
        #expect(pro.modes == [.bayer, .proRAW, .proRAWMax])
        #expect(pro.effective(.proRAWMax) == .proRAWMax)
        #expect(pro.label(.proRAWMax) == "Apple ProRAW Max 48 MP")
        #expect(pro.longEdge(.proRAWMax) == 8064 && pro.longEdge(.bayer) == 4032)
    }

    @Test func otherCameras() {
        var c = mini6
        c.bayer = false
        #expect(c.modes.isEmpty && c.explanation.contains("HEIF"))
        var older = pro   // 12 MP sensor with ProRAW: no "Max"
        older.maxWidth = 4032; older.maxHeight = 3024
        #expect(older.modes == [.bayer, .proRAW])
        #expect(older.effective(.proRAWMax) == .proRAW)
    }
}
