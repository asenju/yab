import CoreGraphics
import Testing
@testable import Fast

/// A picture past the view has Chromium lay the page out at a size of its
/// own. A tab tiled as Yab looks at its tone asked for a part in view that no
/// longer is, was pictured that way, and stayed cut off at its old height.
struct PageShotPastTests {
    @Test func aPartInViewIsPastItOnceTheViewShrinks() {
        let bar = PageShot(rect: CGRect(x: 0, y: 0, width: 1367, height: 120))
        #expect(!bar.past(CGSize(width: 1367, height: 855)))
        #expect(bar.past(CGSize(width: 680, height: 823)))
    }

    @Test func aWholeDocumentIsPastTheViewAndAWholeViewNever() {
        let view = CGSize(width: 680, height: 392)
        #expect(PageShot(rect: CGRect(x: 0, y: 0, width: 680, height: 4000)).past(view))
        #expect(!PageShot().past(view))
        // Half a point off is rounding, not more of the page.
        #expect(!PageShot(rect: CGRect(x: 0, y: 0, width: 680.5, height: 392.5)).past(view))
    }
}
