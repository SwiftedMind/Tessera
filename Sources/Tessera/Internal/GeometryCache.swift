// By Dennis Müller

import Foundation

/// Shared, discardable results of pure geometry computations. NSCache supports concurrent
/// lookups and evicts under memory pressure. Its entries and their keys never mutate.
final class GeometryCache<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
  private final class Index: NSObject {
    let value: Key
    private let cachedHash: Int
    override var hash: Int { cachedHash }

    init(_ value: Key) {
      self.value = value
      cachedHash = value.hashValue
    }

    override func isEqual(_ object: Any?) -> Bool {
      guard let other = object as? Index else { return false }

      return value == other.value
    }
  }

  private final class Entry {
    let value: Value
    init(_ value: Value) { self.value = value }
  }

  private let storage = NSCache<Index, Entry>()

  init(bytes: Int, count: Int) {
    storage.totalCostLimit = bytes
    storage.countLimit = count
  }

  subscript(key: Key) -> Value? { storage.object(forKey: Index(key))?.value }

  func store(_ value: Value, for key: Key, bytes: Int) {
    guard bytes <= storage.totalCostLimit else { return }

    storage.setObject(Entry(value), forKey: Index(key), cost: bytes)
  }
}
