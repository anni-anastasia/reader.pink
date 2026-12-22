import Foundation

/// Knowledge about dots that do not end a sentence. Keys are lowercase, without spaces and the final dot.
enum Abbreviations {
    enum Kind {
        /// Never ends a sentence ("Dr.", "z. B.").
        case always
        /// Ends one only before a typical sentence opener ("Mio.", "u. a.", "U.S.").
        case unlessStarter
        /// Ends one before any capitalised word ("usw.", "etc.").
        case unlessCapital
        /// Is an abbreviation only before a number ("No. 5", "Art. 3"), otherwise an ordinary word.
        case beforeNumber
    }

    static func kind(of key: String) -> Kind? { table[key] }

    private static let table: [String: Kind] = {
        var table: [String: Kind] = [:]
        func add(_ kind: Kind, _ words: String) {
            for word in words.split(whereSeparator: \.isWhitespace) { table[String(word)] = kind }
        }
        add(
            .always,
            """
            z.b d.h d.i i.d.r u.u i.e e.g m.e s.o s.u z.t z.zt zt o.g u.z i.a i.d v.a b.a m.a a.a
            bzw ca vgl evtl ggf ggfs bspw insb insbes inkl exkl zzgl bzgl geb gest verh hrsg hg dt engl frz
            lat griech ital russ urspr dr prof dipl ing hr hrn fr frl nr st mr mrs ms mx messrs mme
            mlle rev hon gen col capt cpt lt sgt maj cmdr adm gov sen rep pres supt vs viz cf approx incl excl
            bd bde röm kgl
            """)
        add(
            .unlessStarter,
            """
            u.a u.ä o.ä.m u.s u.s.a u.k u.n v.chr n.chr v.u.z ph.d m.d b.c a.d d.c l.a jr sr mio mrd tsd jh jhd jhdt
            str std min sek tel ed eds trans aufl ausg verl univ ave blvd rd mt ft dept e.v p.s sog
            """)
        add(
            .unlessCapital,
            """
            usw usf etc u.s.w u.v.m u.v.a o.ä o.dgl u.dgl dgl u.ä.m ff f a.m p.m et.al al inc ltd corp co gmbh
            """)
        add(
            .beforeNumber,
            """
            no nos art kap abb tab abs ziff p pp s vol vols fig figs ch chap sec par anm bl jan feb mar apr jun jul
            aug sep sept okt oct nov dez dec
            """)
        return table
    }()

    /// Languages that write ordinals with a dot ("3. Oktober").
    static let dottedOrdinalLanguages: Set<String> = [
        "de", "gsw", "nds", "lb", "da", "nb", "nn", "no", "fi", "et", "lv", "cs", "sk", "pl", "sl", "hr", "sr",
        "bs", "hu", "tr", "is", "fo",
    ]

    /// Words before a number that make "21." an ordinal: "am 21.", "der 3.".
    static let ordinalLeads = words(
        """
        am der die das dem den des vom zum zur im ins beim bis und oder seit ab ihr ihre ihrem ihren ihrer sein seine
        seinem seinen seiner mein meine meinem meinen meiner unser unsere unserem unseren dieser diesem diesen jeder
        jedem jeden anfang mitte ende montag dienstag mittwoch donnerstag freitag samstag sonnabend sonntag
        """)

    /// Words after a number that make it an ordinal.
    static let ordinalFollowers = words(
        """
        januar jänner februar märz april mai juni juli august september oktober november dezember jahrhundert
        jahrhunderts jahrhunderte jahrtausend jahrtausends geburtstag geburtstags stock stockwerk klasse kapitel
        auflage etage weltkrieg weltkriegs akt szene band teil tag jahrestag hochzeitstag bezirk mal lebensjahr
        """)

    /// Function words that, when capitalised after a dot, almost certainly open a new sentence.
    static let starters = words(
        """
        der die das ein eine einer eines einem einen er sie es wir ihr ich du man und aber doch dann da denn so
        als wenn weil während nachdem bevor obwohl nun jetzt hier dort dies diese dieser dieses in im auf an am bei
        nach vor mit ohne für von zu zum zur aus über unter seit wer was wo wie warum wann nur noch auch nicht
        kein keine keiner sein seine seinen seiner ihre ihren ihrer mein meine jeder jede jedes alle alles viele damals
        später plötzlich trotzdem deshalb außerdem danach dabei dazu schließlich endlich vielleicht ja nein
        the a he she it they we i you his her their its my our this that these those there then but and or if when while
        after before in on at for from with without by as to so not no yes what who where why how now here some all
        each every perhaps finally suddenly later however meanwhile
        """)

    private static func words(_ list: String) -> Set<String> {
        Set(list.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}
