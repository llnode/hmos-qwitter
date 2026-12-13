/**
 * High-performance IDataSource with granular diff notifications.
 * Strictly obeys HarmonyOS ArkUI DataChangeListener single-protocol rule:
 * - Listeners supporting `onDatasetChange` ONLY EVER receive `onDatasetChange(...)`
 *   (RELOAD / ADD / CHANGE) — never mixed with `onDataReloaded` / `onDataAdd` / `onDataChange`
 *   (mixing throws ArkUI runtime Error 401: "onDatasetChange cannot be used with other interface").
 * - Legacy/mock listeners without `onDatasetChange` ONLY receive `onDataReloaded` / `onDataAdd` / `onDataChange`.
 */
export class IncrementalDataSource<T> implements IDataSource {
  private items: T[] = [];
  private readonly listeners: DataChangeListener[] = [];
  private readonly keyOf: (item: T) => string;
  private readonly versionKeyOf?: (item: T) => string;

  constructor(keyOf: (item: T) => string, versionKeyOf?: (item: T) => string) {
    this.keyOf = keyOf;
    this.versionKeyOf = versionKeyOf;
  }

  private itemChanged(prev: T, next: T): boolean {
    if (prev === next) return false;
    if (this.versionKeyOf) {
      return this.versionKeyOf(prev) !== this.versionKeyOf(next);
    }
    return true;
  }

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): T {
    return this.items[index];
  }

  all(): T[] {
    return this.items.slice();
  }

  slice(start: number, end?: number): T[] {
    return this.items.slice(start, end);
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const idx = this.listeners.indexOf(listener);
    if (idx >= 0) {
      this.listeners.splice(idx, 1);
    }
  }

  update(next: T[]): void {
    const prev = this.items;
    if (prev.length === 0 && next.length === 0) return;

    // Fast path 1: pure tail append (pagination scroll)
    if (prev.length > 0 && next.length > prev.length) {
      let prefixMatches = true;
      for (let i = 0; i < prev.length; i++) {
        if (this.keyOf(prev[i]) !== this.keyOf(next[i])) {
          prefixMatches = false;
          break;
        }
      }
      if (prefixMatches) {
        const oldLen = prev.length;
        const addedCount = next.length - oldLen;
        const changedIndices: number[] = [];
        for (let i = 0; i < oldLen; i++) {
          if (this.itemChanged(prev[i], next[i])) {
            changedIndices.push(i);
          }
        }
        this.items = next;
        this.notifyTailAppend(oldLen, addedCount, changedIndices);
        return;
      }

      // Fast path 1b: pure head prepend (e.g. "查看 N 条新帖" or refresh prepending new items)
      const prepended = next.length - prev.length;
      let suffixMatches = true;
      for (let i = 0; i < prev.length; i++) {
        if (this.keyOf(prev[i]) !== this.keyOf(next[prepended + i])) {
          suffixMatches = false;
          break;
        }
      }
      if (suffixMatches && prepended > 0) {
        const changedSuffixIndices: number[] = [];
        for (let i = 0; i < prev.length; i++) {
          if (this.itemChanged(prev[i], next[prepended + i])) {
            changedSuffixIndices.push(prepended + i);
          }
        }
        this.items = next;
        this.notifyHeadPrepend(prepended, changedSuffixIndices);
        return;
      }
    }

    // Fast path 2: same length & same key sequence (in-place metadata enrichment)
    if (prev.length === next.length && prev.length > 0) {
      let keysMatch = true;
      for (let i = 0; i < prev.length; i++) {
        if (this.keyOf(prev[i]) !== this.keyOf(next[i])) {
          keysMatch = false;
          break;
        }
      }
      if (keysMatch) {
        const changedIndices: number[] = [];
        for (let i = 0; i < next.length; i++) {
          if (this.itemChanged(prev[i], next[i])) {
            changedIndices.push(i);
          }
        }
        this.items = next;
        if (changedIndices.length > 0) {
          this.notifyChanges(changedIndices);
        }
        return;
      }
    }

    // Structural change (initial load / refresh / tab switch / reorder / clear)
    this.items = next;
    this.notifyReload();
  }

  clear(): void {
    if (this.items.length === 0) return;
    this.items = [];
    this.notifyReload();
  }

  private notifyTailAppend(oldLen: number, addedCount: number, changedIndices: number[]): void {
    const ops: DataOperation[] = [];
    for (let j = 0; j < changedIndices.length; j++) {
      ops.push({ type: DataOperationType.CHANGE, index: changedIndices[j] });
    }
    if (addedCount > 0) {
      ops.push({ type: DataOperationType.ADD, index: oldLen, count: addedCount });
    }
    if (ops.length === 0) return;
    const snapshot = this.listeners.slice();
    for (let i = 0; i < snapshot.length; i++) {
      const listener = snapshot[i];
      if (typeof listener.onDatasetChange === 'function') {
        listener.onDatasetChange(ops);
      } else {
        for (let j = 0; j < changedIndices.length; j++) {
          listener.onDataChange(changedIndices[j]);
        }
        for (let k = 0; k < addedCount; k++) {
          listener.onDataAdd(oldLen + k);
        }
      }
    }
  }

  private notifyHeadPrepend(prepended: number, changedSuffixIndices: number[]): void {
    const ops: DataOperation[] = [{ type: DataOperationType.ADD, index: 0, count: prepended }];
    for (let j = 0; j < changedSuffixIndices.length; j++) {
      ops.push({ type: DataOperationType.CHANGE, index: changedSuffixIndices[j] });
    }
    const snapshot = this.listeners.slice();
    for (let i = 0; i < snapshot.length; i++) {
      const listener = snapshot[i];
      if (typeof listener.onDatasetChange === 'function') {
        listener.onDatasetChange(ops);
      } else {
        for (let k = 0; k < prepended; k++) {
          listener.onDataAdd(k);
        }
        for (let j = 0; j < changedSuffixIndices.length; j++) {
          listener.onDataChange(changedSuffixIndices[j]);
        }
      }
    }
  }

  private notifyChanges(indices: number[]): void {
    const ops: DataOperation[] = [];
    for (let j = 0; j < indices.length; j++) {
      ops.push({ type: DataOperationType.CHANGE, index: indices[j] });
    }
    const snapshot = this.listeners.slice();
    for (let i = 0; i < snapshot.length; i++) {
      const listener = snapshot[i];
      if (typeof listener.onDatasetChange === 'function') {
        listener.onDatasetChange(ops);
      } else {
        for (let j = 0; j < indices.length; j++) {
          listener.onDataChange(indices[j]);
        }
      }
    }
  }

  private notifyReload(): void {
    const snapshot = this.listeners.slice();
    for (let i = 0; i < snapshot.length; i++) {
      const listener = snapshot[i];
      if (typeof listener.onDatasetChange === 'function') {
        listener.onDatasetChange([{ type: DataOperationType.RELOAD }]);
      } else {
        listener.onDataReloaded();
      }
    }
  }
}
