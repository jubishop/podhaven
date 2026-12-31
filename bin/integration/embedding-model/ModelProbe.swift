import Foundation

// Runs the app's own BGESmall on the bundled model, which must be in a BGESmall folder beside this
// program. The expected values come from the original PyTorch model.
@main struct ModelProbe {
  static func main() async throws {
    let bgeSmall = try await BGESmall.load()
    let short = try await bgeSmall.embedding(
      title: "Café culture",
      description: "How Vienna's coffee houses shaped modern science, art, and politics."
    )
    let sentence = "The history of science follows people who asked how the world works. "
    let long = try await bgeSmall.embedding(
      title: "The history of science follows people who asked how the world works",
      description: String(repeating: sentence, count: 59)
    )

    expect(short.vector.count == 384, "The vector has \(short.vector.count) values")
    expect(short.tokenCount < BGESmall.maximumTokenCount, "The short text filled the token limit")
    expect(long.tokenCount == BGESmall.maximumTokenCount, "The long text has \(long.tokenCount) tokens")
    expect(short.vector, startsWith: [0.0448, 0.0709, 0.0338, -0.0024, 0.0306, 0.0014, -0.0034])
    expect(long.vector, startsWith: [0.0148, 0.0699, -0.0371, 0.0143, 0.018, -0.0393, 0.032])
    let similarity = zip(short.vector, long.vector).reduce(0) { $0 + $1.0 * $1.1 }
    expect(abs(similarity - 0.6263) < 0.005, "The two texts' similarity is \(similarity)")
    print("The bundled model gives the original model's vectors.")
  }

  private static func expect(_ vector: [Float], startsWith expected: [Float]) {
    let start = Array(vector.prefix(expected.count))
    expect(
      zip(start, expected).allSatisfy { abs($0 - $1) < 0.002 },
      "The vector starts with \(start), not \(expected)"
    )
  }

  private static func expect(_ passed: Bool, _ failure: String) {
    guard !passed else { return }
    print("error: \(failure)")
    exit(1)
  }
}
