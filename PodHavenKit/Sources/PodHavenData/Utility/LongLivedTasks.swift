// Copyright Justin Bishop, 2026

public import FactoryKit
import PodHavenKit

extension Container {
  public var longLivedTasks: Factory<LongLivedTasks> {
    Factory(self) { LongLivedTasks() }.scope(.cached)
  }
}

// Owns tasks that can outlive what starts them, such as loops over streams that never finish, and
// cancels those still running when its container releases it. Resolve it where a task
// starts rather than storing it, so the container stays its only owner.
public final class LongLivedTasks: Sendable {
  // Each task holds its registration as a task-local value, which the runtime releases once the
  // task, and any task it starts outside `run`, has finished; the release drops the task's handle.
  private final class Registration: Sendable {
    @TaskLocal static var current: Registration?

    weak let owner: LongLivedTasks?

    init(owner: LongLivedTasks) {
      self.owner = owner
    }

    deinit {
      let id = ObjectIdentifier(self)
      owner?.tasks { $0[id] = nil }
    }
  }

  private let tasks = ThreadSafe<[ObjectIdentifier: Task<Void, Never>]>([:])

  fileprivate init() {}

  deinit {
    for task in tasks().values { task.cancel() }
  }

  @discardableResult
  public func run(
    priority: TaskPriority? = nil,
    operation: @Sendable @escaping @isolated(any) () async -> Void
  ) -> Task<Void, Never> {
    let registration = Registration(owner: self)
    let task = Registration.$current.withValue(registration) {
      Task(priority: priority, operation: operation)
    }
    withExtendedLifetime(registration) {
      tasks { $0[ObjectIdentifier(registration)] = task }
    }
    return task
  }
}
