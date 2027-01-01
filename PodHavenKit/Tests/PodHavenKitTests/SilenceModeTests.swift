// Copyright Justin Bishop, 2027

import PodHavenData
import Testing

@Suite("Silence modes")
struct SilenceModeTests {
  @Test("all precedence combinations distinguish Off from inheritance")
  func precedence() {
    let choices: [SilenceMode?] = [nil] + SilenceMode.allCases.map { Optional($0) }
    for global in SilenceMode.allCases {
      for podcast in choices {
        for temporary in choices {
          #expect(
            SilenceMode.resolve(temporary: temporary, podcast: podcast, global: global)
              == (temporary ?? podcast ?? global)
          )
        }
      }
    }
  }
}
