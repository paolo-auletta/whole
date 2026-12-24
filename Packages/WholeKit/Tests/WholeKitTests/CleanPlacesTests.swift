import Testing

@testable import WholeKit

struct CleanPlacesTests {
    private let review = CleanReview(.debugSample([], gaps: []))

    @Test func theFirstOneStartsAndTheSecondJoins() {
        var places = CleanPlaces()
        let first = places.open(.popover, .closed)
        #expect(first == .start)
        let second = places.open(.page, .loading(nil))
        #expect(second == .nothing)
        #expect(places.open == [.popover, .page])
        let again = places.open(.page, .ready(review, expired: false))
        #expect(again == .nothing)
    }

    @Test func oneCanJoinARun() {
        var places = CleanPlaces([.popover])
        let joined = places.open(.page, .running(review))
        #expect(joined == .nothing)
        #expect(places.open == [.popover, .page])
    }

    @Test func theListEndsWithTheLastPlace() {
        var places = CleanPlaces([.popover, .page])
        let ready = CleanReviewState.ready(review, expired: false)
        let popover = places.close(.popover, ready)
        #expect(!popover)
        #expect(places.open == [.page])
        // One that isn't open ends nothing.
        let popoverAgain = places.close(.popover, ready)
        #expect(!popoverAgain)
        let page = places.close(.page, ready)
        #expect(page)
    }

    @Test func aRunKeepsItsPlaces() {
        var places = CleanPlaces([.popover])
        let closed = places.close(.popover, .running(review))
        #expect(!closed)
        #expect(places.open == [.popover])
    }

    @Test func anotherListAfterAResultIsOnlyForWhoAsked() {
        var places = CleanPlaces([.popover])
        let finished = CleanReviewState.finished(review, message: "", warning: false, cleared: nil)
        let another = places.open(.page, finished)
        #expect(another == .again)
        #expect(places.open == [.page])
    }

    @Test func anOldOrFailedListIsMadeAgainForBoth() {
        var places = CleanPlaces([.popover])
        let expired = places.open(.page, .ready(review, expired: true))
        #expect(expired == .again)
        let failed = places.open(.page, .failed(""))
        #expect(failed == .again)
        #expect(places.open == [.popover, .page])
        places.ended()
        #expect(places.open.isEmpty)
    }

    /// A visit ends as its place closes or leaves view, also when another list takes it or the list ends, and only for
    /// an open place.
    @Test func aVisitEndsWithClosingLeavingViewOrTheList() {
        var places = CleanPlaces([.popover, .page])
        let ready = CleanReviewState.ready(review, expired: false)
        places.leftView(.page)
        #expect(places.visit(.page) == 1 && places.visit(.popover) == 0)
        _ = places.close(.popover, ready)
        places.leftView(.popover)
        #expect(places.visit(.popover) == 1)
        _ = places.open(.popover, .finished(review, message: "", warning: false, cleared: nil))
        #expect(places.open == [.popover] && places.visit(.page) == 2 && places.visit(.popover) == 1)
        places.ended()
        #expect(places.visit(.popover) == 2 && places.visit(.page) == 2)
    }
}
