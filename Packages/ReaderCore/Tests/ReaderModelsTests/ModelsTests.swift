import Foundation
import ReaderModels
import Testing

@Test func locatorsSortInReadingOrder() {
    let a = Locator(spineIndex: 1, blockIndex: 9, offset: 50)
    let b = Locator(spineIndex: 2)
    let c = Locator(spineIndex: 2, blockIndex: 0, offset: 3)
    #expect([c, b, a].sorted() == [a, b, c])
}

@Test func languageOverrideWins() {
    var book = Book(title: "T", language: "en")
    #expect(book.effectiveLanguage == "en")
    book.languageOverride = "de"
    #expect(book.effectiveLanguage == "de")
}
