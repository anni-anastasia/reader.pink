import Foundation
import ReaderModels
import Testing

@testable import ReaderText

struct SpokenFormTests {
    private func german(_ text: String) -> String {
        SpokenForm.tokens(text, language: "de-DE").map(\.spoken).joined(separator: " ")
    }

    @Test(arguments: [
        (
            "Im Jahr 1888 lebten hier etwa 3500 Menschen.",
            "Im Jahr achtzehnhundertachtundachtzig lebten hier etwa dreitausendfünfhundert Menschen."
        ),
        ("Es war 1912.", "Es war neunzehnhundertzwölf."),
        ("im Jahr 2024", "im Jahr zweitausendvierundzwanzig"),
        ("die 1920er Jahre", "die neunzehnhundertzwanziger Jahre"),
        ("von 1914–1918", "von neunzehnhundertvierzehn bis neunzehnhundertachtzehn"),
        ("1.234.567 Euro", "eine Million zweihundertvierunddreißigtausendfünfhundertsiebenundsechzig Euro"),
        ("12,5 Meter", "zwölf Komma fünf Meter"),
        ("Das kostet 12,50 Euro, also 20 % mehr.", "Das kostet zwölf Euro fünfzig, also zwanzig Prozent mehr."),
        ("5 km weiter, 30°", "fünf Kilometer weiter, dreißig Grad"),
        ("Agent 007", "Agent null null sieben"),
        ("1 Kilo und 101", "ein Kilo und hunderteins".replacingOccurrences(of: "hunderteins", with: "einhunderteins")),
    ])
    func readsNumbers(written: String, spoken: String) { #expect(german(written) == spoken) }

    @Test(arguments: [
        ("Am 3. März 1912 fuhr er.", "Am dritten März neunzehnhundertzwölf fuhr er."),
        ("Der 21. Mai", "Der einundzwanzigste Mai"),
        ("3. März", "dritter März"),
        ("Berlin, den 7.4.1901", "Berlin, den siebten April neunzehnhunderteins"),
        ("im 19. Jahrhundert", "im neunzehnten Jahrhundert"),
        ("Er war 12.", "Er war zwölf."),
        ("um 14:35 Uhr ab", "um vierzehn Uhr fünfunddreißig ab"),
        ("um 9.05 Uhr.", "um neun Uhr fünf."),
        ("um 1 Uhr", "um ein Uhr"),
    ])
    func readsDatesAndTimes(written: String, spoken: String) { #expect(german(written) == spoken) }

    @Test(arguments: [
        ("Ludwig XIV. regierte", "Ludwig der Vierzehnte regierte"),
        ("unter Ludwig XIV. lebte", "unter Ludwig dem Vierzehnten lebte"),
        ("das Schloss Ludwigs XIV. brannte", "das Schloss Ludwigs des Vierzehnten brannte"),
        ("Papst Pius IX. starb", "Papst Pius der Neunte starb"),
        ("Kapitel IV", "Kapitel vier"),
        ("II.", "zwei."),
        ("Ich ging mit I. Meier", "Ich ging mit I. Meier"),
        ("VIEL Erfolg", "Viel Erfolg"),
    ])
    func readsRomanNumerals(written: String, spoken: String) { #expect(german(written) == spoken) }

    @Test(arguments: [
        ("Sie ging, z. B. sonntags, d.h. oft.", "Sie ging, zum Beispiel sonntags, das heißt oft."),
        ("Äpfel, Birnen usw.", "Äpfel, Birnen und so weiter."),
        ("(vgl. S. 12)", "(vergleiche Seite zwölf)"),
        ("Herr Dr. Müller, Schillerstr. 27.", "Herr Doktor Müller, Schillerstraße siebenundzwanzig."),
        ("Müller & Söhne", "Müller und Söhne"),
        ("44 v. Chr. starb er", "vierundvierzig vor Christus starb er"),
        ("„Ja“, sagte sie. »Nr. 5!«", "„Ja“, sagte sie. »Nummer fünf!«"),
    ])
    func readsAbbreviations(written: String, spoken: String) { #expect(german(written) == spoken) }

    @Test(arguments: [
        ("Gewiß, daß er mußte", "Gewiss, dass er musste"),
        ("Ein bißchen Haß, häßlich, der Schluß", "Ein bisschen Hass, hässlich, der Schluss"),
        ("Er vergißt den Prozeß und läßt es", "Er vergisst den Prozess und lässt es"),
        ("Rußland, Mißtrauen, das Schloß", "Russland, Misstrauen, das Schloss"),
        ("groß bloß Fuß Spaß Gefäß ließ heiß weiß", "groß bloß Fuß Spaß Gefäß ließ heiß weiß"),
        ("Straße Muße müßig mäßig süß Grüße saß vergaß", "Straße Muße müßig mäßig süß Grüße saß vergaß"),
        ("quer über die Straße, überquerte", "kwer über die Straße, überkwerte"),
    ])
    func respellsWords(written: String, spoken: String) { #expect(german(written) == spoken) }

    @Test func keepsRangesInTheText() {
        let text = "Er kam z. B. um 14:35 Uhr nach  Köln."
        let tokens = SpokenForm.tokens(text, language: "de")
        let written = tokens.map {
            (text as NSString).substring(with: .init(location: $0.range.start, length: $0.range.length))
        }
        #expect(written == ["Er", "kam", "z. B.", "um", "14:35 Uhr", "nach", "Köln."])
    }

    @Test func leavesOtherLanguagesAlone() {
        #expect(
            SpokenForm.tokens("In 1888, e.g. CHAPTER 5", language: "en").map(\.spoken) == [
                "In", "1888,", "e.g.", "Chapter", "5",
            ])
    }
}
