import Foundation
import Testing
@testable import JackdawCore

@Suite("Viewer")
struct ViewerMathTests {
    @Test("The cache keeps at most its count, dropping the least recently used")
    func countBound() {
        var cache = BoundedCache<Int, String>(countLimit: 3, costLimit: 1_000)
        for i in 1...3 { cache.insert("\(i)", for: i, cost: 10) }
        _ = cache.value(for: 1)            // 1 is now the most recent; 2 is next out
        cache.insert("4", for: 4, cost: 10)
        #expect(cache.count == 3)
        #expect(cache.peek(2) == nil)
        #expect(cache.keys == [3, 1, 4])
        #expect(cache.totalCost == 30)
    }

    @Test("The cache keeps within its byte budget")
    func costBound() {
        var cache = BoundedCache<Int, String>(countLimit: 10, costLimit: 100)
        cache.insert("a", for: 1, cost: 40)
        cache.insert("b", for: 2, cost: 40)
        cache.insert("c", for: 3, cost: 40)  // 120 > 100: 1 goes
        #expect(cache.keys == [2, 3])
        #expect(cache.totalCost == 80)
        cache.insert("big", for: 4, cost: 101)  // more than the whole budget: not kept, nothing evicted
        #expect(cache.peek(4) == nil)
        #expect(cache.keys == [2, 3])
        cache.insert("whole", for: 5, cost: 100)  // exactly the budget: everything else goes
        #expect(cache.keys == [5])
        #expect(cache.totalCost == 100)
    }

    @Test("Replacing and removing keep the cost right")
    func replaceAndRemove() {
        var cache = BoundedCache<String, Int>(countLimit: 4, costLimit: 100)
        cache.insert(1, for: "a", cost: 30)
        cache.insert(2, for: "a", cost: 50)
        #expect(cache.count == 1)
        #expect(cache.totalCost == 50)
        #expect(cache.peek("a") == 2)
        cache.remove("a")
        #expect(cache.totalCost == 0)
        cache.insert(3, for: "b", cost: 20)
        cache.removeAll()
        #expect(cache.count == 0 && cache.totalCost == 0)
        var none = BoundedCache<String, Int>(countLimit: 0, costLimit: 100)
        none.insert(1, for: "a", cost: 1)
        #expect(none.count == 0)
    }

    @Test("Neighbours to decode ahead: next, previous, after next, inside the list")
    func neighbours() {
        #expect(ViewerPrefetch.neighbours(of: 5, count: 10) == [6, 4, 7])
        #expect(ViewerPrefetch.neighbours(of: 0, count: 10) == [1, 2])
        #expect(ViewerPrefetch.neighbours(of: 9, count: 10) == [8])
        #expect(ViewerPrefetch.neighbours(of: 0, count: 1) == [])
        #expect(ViewerPrefetch.neighbours(of: 3, count: 2) == [])
    }

    @Test("Swipe down: far enough or a flick closes; short or upward springs back")
    func dismiss() {
        let h = 800.0
        #expect(ViewerDismiss.closes(dy: 170, velocityY: 0, height: h))        // past a fifth
        #expect(!ViewerDismiss.closes(dy: 150, velocityY: 0, height: h))       // short, slow
        #expect(ViewerDismiss.closes(dy: 40, velocityY: 1_000, height: h))     // a flick
        #expect(!ViewerDismiss.closes(dy: 300, velocityY: -600, height: h))    // flicked back up
        #expect(!ViewerDismiss.closes(dy: -100, velocityY: 1_000, height: h))  // above the start
        #expect(!ViewerDismiss.closes(dy: .nan, velocityY: 0, height: h))
        #expect(!ViewerDismiss.closes(dy: 300, velocityY: 0, height: 0))
    }

    @Test("While dragged the photo shrinks and the background fades")
    func dismissFeedback() {
        let h = 800.0
        #expect(ViewerDismiss.scale(dy: 0, height: h) == 1)
        #expect(ViewerDismiss.scale(dy: 400, height: h) == 0.8)
        #expect(ViewerDismiss.scale(dy: 2_000, height: h) == ViewerDismiss.minimumScale)
        #expect(ViewerDismiss.scale(dy: -200, height: h) == 1)
        #expect(ViewerDismiss.backgroundOpacity(dy: 0, height: h) == 1)
        #expect(ViewerDismiss.backgroundOpacity(dy: 200, height: h) == 0.5)
        #expect(ViewerDismiss.backgroundOpacity(dy: 600, height: h) == 0)
    }

    @Test("Only a mostly downward drag starts closing; sideways pages")
    func dismissStarts() {
        #expect(ViewerDismiss.starts(dx: 2, dy: 10))
        #expect(ViewerDismiss.starts(dx: -8, dy: 10))
        #expect(!ViewerDismiss.starts(dx: 12, dy: 10))
        #expect(!ViewerDismiss.starts(dx: 0, dy: -10))
        #expect(!ViewerDismiss.starts(dx: 0, dy: 0))
    }

    @Test("A screen-sized decode is the photo fitted to the screen in pixels, never upscaled")
    func fit() {
        let screen = CGSize(width: 402, height: 874)  // points, @3x
        // 48 MP landscape: the width limits it, 1206 px wide.
        #expect(ViewerZoom.fitPixels(image: CGSize(width: 8064, height: 6048), bounds: screen, scale: 3)
                == CGSize(width: 1206, height: 905))
        #expect(ViewerZoom.screenMaxPixel(image: CGSize(width: 8064, height: 6048), bounds: screen, scale: 3) == 1206)
        // 3:4 portrait on a taller screen: still the width limits it, 1206 × 1608.
        #expect(ViewerZoom.screenMaxPixel(image: CGSize(width: 3024, height: 4032), bounds: screen, scale: 3) == 1608)
        // Taller than the screen's shape: the height limits it, 2622 px.
        #expect(ViewerZoom.fitPixels(image: CGSize(width: 1000, height: 4000), bounds: screen, scale: 3) == CGSize(width: 656, height: 2622))
        // Smaller than the screen: as it is.
        #expect(ViewerZoom.fitPixels(image: CGSize(width: 640, height: 480), bounds: screen, scale: 3) == CGSize(width: 640, height: 480))
        #expect(ViewerZoom.fitPixels(image: .zero, bounds: screen, scale: 3) == .zero)
    }

    @Test("A sharper decode only once zoomed past what is decoded")
    func detail() {
        let fitted = CGSize(width: 402, height: 301)
        let decoded = CGSize(width: 1206, height: 905)
        #expect(!ViewerZoom.needsDetail(zoom: 1, fittedPoints: fitted, scale: 3, decodedPixels: decoded))
        #expect(!ViewerZoom.needsDetail(zoom: 1.2, fittedPoints: fitted, scale: 3, decodedPixels: decoded))
        #expect(ViewerZoom.needsDetail(zoom: 1.5, fittedPoints: fitted, scale: 3, decodedPixels: decoded))
        #expect(!ViewerZoom.needsDetail(zoom: .nan, fittedPoints: fitted, scale: 3, decodedPixels: decoded))
    }

    @Test("Double-tap zooms around the tapped point")
    func zoomRect() {
        let r = ViewerZoom.rect(around: CGPoint(x: 100, y: 200), bounds: CGSize(width: 400, height: 800), zoom: 2.5)
        #expect(r == CGRect(x: 20, y: 40, width: 160, height: 320))
        #expect(ViewerZoom.rect(around: .zero, bounds: .zero, zoom: 2) == .zero)
    }

    @Test("Fitting keeps the aspect and centres")
    func fitRect() {
        let r = ViewerZoom.fitRect(aspect: 4.0 / 3.0, in: CGRect(x: 0, y: 0, width: 400, height: 800))
        #expect(r == CGRect(x: 0, y: 250, width: 400, height: 300))
        let tall = ViewerZoom.fitRect(aspect: 0.25, in: CGRect(x: 0, y: 0, width: 400, height: 800))
        #expect(tall == CGRect(x: 100, y: 0, width: 200, height: 800))
    }
}
