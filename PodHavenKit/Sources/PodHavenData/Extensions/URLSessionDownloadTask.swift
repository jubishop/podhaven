// Copyright Justin Bishop, 2025

public import Foundation
public import Tagged

extension URLSessionDownloadTask: DownloadingTask {
  public typealias ID = Tagged<URLSessionDownloadTask, Int>
  public var taskID: ID { ID(taskIdentifier) }
}
