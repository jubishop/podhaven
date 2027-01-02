// Copyright Justin Bishop, 2026

import PodHavenData
import Testing

@Suite("of LucideIcon tests")
struct LucideIconTests {
  @Test("every icon belongs to exactly one category group")
  func groupsCoverAllCasesUniquely() {
    let grouped = LucideIcon.groups.flatMap { $0.entries.map(\.icon) }
    #expect(grouped.count == LucideIcon.allCases.count)
    #expect(Set(grouped) == Set(LucideIcon.allCases))
  }

  @Test("default icons resolve from their stored rawValues")
  func defaultsResolve() {
    #expect(LucideIcon(rawValue: "tag") == .tag)
    #expect(LucideIcon(rawValue: "list-music") == .listMusic)
  }
}
