import 'measured_block.dart';
import 'vertical/vertical_typesetting.dart';

/// 横排保留行测量，竖排只保存可复用的字形与前进量。两种结果各有独立的容量预算。
class BlockMeasurementCache extends _Measurements<MeasuredBlock> {
  BlockMeasurementCache({super.capacity, super.maxTextUnits});
  @override
  int length(MeasuredBlock value) => value.text.length;
}

class VerticalMeasurements extends _Measurements<List<VerticalUnit>> {
  VerticalMeasurements({super.capacity, super.maxTextUnits});
  @override
  int length(List<VerticalUnit> value) =>
      value.isEmpty ? 1 : value.last.end + 1;
}

abstract class _Measurements<T extends Object> {
  _Measurements({this.capacity = 512, this.maxTextUnits = 200000});
  final int capacity, maxTextUnits;
  final _entries = <Object, T>{};
  int _textUnits = 0;
  int hits = 0, misses = 0, evictions = 0;
  int get textUnits => _textUnits;
  int length(T value);
  T? get(Object key) {
    final value = _entries.remove(key);
    if (value != null) {
      hits++;
      _entries[key] = value;
    } else {
      misses++;
    }
    return value;
  }

  void put(Object key, T value) {
    final previous = _entries.remove(key);
    if (previous != null) _textUnits -= length(previous);
    final cost = length(value);
    if (cost > maxTextUnits) return;
    _entries[key] = value;
    _textUnits += cost;
    while (_entries.length > capacity || _textUnits > maxTextUnits) {
      _textUnits -= length(_entries.remove(_entries.keys.first)!);
      evictions++;
    }
  }

  void clear() {
    _entries.clear();
    _textUnits = 0;
  }
}
