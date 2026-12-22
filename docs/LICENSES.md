# Third-party licenses

| Dependency | Version | License | Shipped | Purpose |
|---|---|---|---|---|
| GRDB.swift | 7.12.0 | MIT | yes | SQLite |
| ZIPFoundation | 0.9.20 | MIT | yes | Reading EPUB archives |
| Supertonic 3 weights | FluidInference/supertonic-3-coreml @ 2b5b939 | BigScience Open RAIL-M | yes, unmodified from that source | Neural voices |
| Supertonic reference code | github.com/supertone-inc/supertonic | MIT | adapted in `SupertonicModel.swift` | Inference steps |

Open RAIL-M is not a classic open source license: it allows commercial use and redistribution, but its use restrictions (Attachment A) must be passed on to users, and machine-generated audio must be recognisable as such. The app ships the full text and labels these voices "AI voice".

License texts ship in the app (Settings → About → Licenses).
