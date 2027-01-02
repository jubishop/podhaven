// Copyright Justin Bishop, 2025

import Foundation
public import IdentifiedCollections
public import Observation
import OrderedCollections

@Observable @MainActor public class PowerList<Item: Searchable & Sendable>: SelectableList
where Item.ID: Sendable {
  // MARK: - SelectableList

  private var _isSelecting = false
  public var isSelecting: Bool { _isSelecting }
  public func setSelecting(_ value: Bool) {
    _isSelecting = value
    // Ending a selection session discards its picks so a stale checkmark
    // can't leak into a later session.
    if !value {
      isSelected.removeAll()
    }
  }

  public var anySelected: Bool { filteredEntries.contains { isSelected[$0.id] } }
  public var anyNotSelected: Bool { filteredEntries.contains { !isSelected[$0.id] } }

  public var isSelected = BindableDictionary<Item.ID, Bool>(defaultValue: false)
  public var selectedEntries: IdentifiedArrayOf<Item> {
    filteredEntries.filter({ isSelected[$0.id] })
  }
  public var selectedEntryIDs: [Item.ID] { selectedEntries.ids.elements }

  public func selectAllEntries() {
    for entry in filteredEntries {
      isSelected[entry.id] = true
    }
  }
  public func unselectAllEntries() {
    for entry in filteredEntries {
      isSelected[entry.id] = false
    }
  }

  // MARK: - Private State Caching

  private var searchTerms: [String] = [] {
    didSet { scheduleEntriesUpdate() }
  }
  // The entries last assigned to `allEntries`, which trails them until their
  // sort and filter land.
  public private(set) var baselineEntries = IdentifiedArrayOf<Item>()

  // MARK: - Entry List Getters / Setters

  private var _allEntries = IdentifiedArrayOf<Item>()
  public var allEntries: IdentifiedArrayOf<Item> {
    get { _allEntries }
    set {
      baselineEntries = newValue
      scheduleEntriesUpdate()
    }
  }
  public private(set) var filteredEntries = IdentifiedArrayOf<Item>()
  public var filteredEntryIDs: [Item.ID] { filteredEntries.ids.elements }

  // MARK: - Debounce Management

  @ObservationIgnored var debounceDuration: Duration {
    get { filterDebouncer.debounceDuration }
    set { filterDebouncer.debounceDuration = newValue }
  }
  @ObservationIgnored private lazy var filterDebouncer = Debouncer(initialValue: "") {
    [weak self] filterText in
    guard let self else { return }
    searchTerms =
      filterText
      .lowercased()
      .split(separator: /\s+/)
      .map { String($0) }
  }

  // MARK: - Customization Parameters

  public var filterMethod: (@Sendable (Item) -> Bool)? {
    didSet { scheduleEntriesUpdate() }
  }
  public var sortMethod: (@Sendable (Item, Item) -> Bool)? {
    didSet { scheduleEntriesUpdate() }
  }
  public var entryFilter: String {
    get { filterDebouncer.currentValue }
    set { filterDebouncer.currentValue = newValue }
  }

  // MARK: - Initialization

  public init(
    filterMethod: (@Sendable (Item) -> Bool)? = nil,
    sortMethod: (@Sendable (Item, Item) -> Bool)? = nil,
    debounceDuration: Duration = .zero
  ) {
    self.filterMethod = filterMethod
    self.sortMethod = sortMethod
    filterDebouncer.debounceDuration = debounceDuration
  }

  // MARK: - Private Helpers

  @ObservationIgnored private var entriesTask: Task<Void, Never>?

  // Returns once filteredEntries reflects the latest entries, sort, filter,
  // and search terms, including any update scheduled while it waits.
  func waitForFilteredEntries() async {
    while let entriesTask {
      await entriesTask.value
    }
  }

  private func scheduleEntriesUpdate() {
    entriesTask?.cancel()
    entriesTask = nil

    guard !baselineEntries.isEmpty else {
      _allEntries = []
      filteredEntries = []
      return
    }

    // Nothing to compute: skip the async hop so filteredEntries updates in the
    // same runloop turn as baselineEntries, avoiding a one-frame stale render.
    if sortMethod == nil, filterMethod == nil, searchTerms.isEmpty {
      _allEntries = baselineEntries
      filteredEntries = baselineEntries
      return
    }

    entriesTask = Task { [weak self, baselineEntries, sortMethod, filterMethod, searchTerms] in
      let (allEntries, filteredEntries) = await Self.computeEntries(
        baselineEntries: baselineEntries,
        sortMethod: sortMethod,
        filterMethod: filterMethod,
        searchTerms: searchTerms
      )
      guard !Task.isCancelled, let self else { return }

      self._allEntries = allEntries
      self.filteredEntries = filteredEntries
      self.entriesTask = nil
    }
  }

  @concurrent private nonisolated static func computeEntries(
    baselineEntries: IdentifiedArrayOf<Item>,
    sortMethod: (@Sendable (Item, Item) -> Bool)?,
    filterMethod: (@Sendable (Item) -> Bool)?,
    searchTerms: [String]
  ) async -> (IdentifiedArrayOf<Item>, IdentifiedArrayOf<Item>) {
    let allEntries = sortMethod.map { baselineEntries.sorted(by: $0) } ?? baselineEntries
    let filteredByMethod = filterMethod.map { allEntries.filter($0) } ?? allEntries

    guard !searchTerms.isEmpty else {
      return (allEntries, filteredByMethod)
    }

    let filteredBySearchTerms = filteredByMethod.filter { entry in
      let searchable = entry.searchableString.lowercased()
      return searchTerms.allSatisfy { searchable.contains($0) }
    }

    return (allEntries, filteredBySearchTerms)
  }
}
