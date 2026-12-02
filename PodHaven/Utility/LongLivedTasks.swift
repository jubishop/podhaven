// Copyright Justin Bishop, 2026

import FactoryKit

extension Container {
  var longLivedTasks: Factory<LongLivedTasks> {
    Factory(self) { LongLivedTasks() }.scope(.cached)
  }
}

// Owns tasks that run until something cancels them, such as loops over streams that never
// finish, and cancels those still running when its container releases it. Resolve it where a task
// starts rather than storing it, so the container stays its only owner.
final class LongLivedTasks: Sendable {
  private let tasks = ThreadSafe<[Task<Void, Never>]>([])

  fileprivate init() {}

  deinit {
    for task in tasks() { task.cancel() }
  }

  // A caller that keeps the task to replace it later cancels it first, so dropping cancelled
  // tasks here keeps a replaced task from staying in this list.
  @discardableResult
  func run(
    priority: TaskPriority? = nil,
    operation: @Sendable @escaping @isolated(any) () async -> Void
  ) -> Task<Void, Never> {
    let task = Task(priority: priority, operation: operation)
    tasks { tasks in
      tasks.removeAll { $0.isCancelled }
      tasks.append(task)
    }
    return task
  }
}
