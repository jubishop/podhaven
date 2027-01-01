import Logging
import System

public enum Assert {
  private static let log = Log.as(LogSubsystem.App.assert)

  public static func fatal(
    _ message: String,
    file: String = #fileID,
    function: String = #function,
    line: UInt = #line
  ) -> Never {
    log.critical(
      Logger.Message(stringLiteral: message),
      file: file,
      function: function,
      line: line
    )

    fatalError(
      """
      ----------------------------------------------------------------------------------------------
      ❗️ Fatal from: [\(String(describing: FilePath(file).stem)):\(line) \(function)]
      \(message)
      ----------------------------------------------------------------------------------------------
      """
    )
  }

  public static func precondition(
    _ condition: Bool,
    _ message: String,
    file: String = #fileID,
    function: String = #function,
    line: UInt = #line
  ) {
    guard !condition else { return }

    fatal(message, file: file, function: function, line: line)
  }
}
