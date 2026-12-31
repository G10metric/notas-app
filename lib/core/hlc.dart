/// Hybrid Logical Clock. A representação em string é ordenável lexicograficamente.
class Hlc implements Comparable<Hlc> {
  final int millis;
  final int counter;
  final String node;

  const Hlc(this.millis, this.counter, this.node);

  static const zero = Hlc(0, 0, '');

  factory Hlc.parse(String s) {
    final parts = s.split('-');
    return Hlc(int.parse(parts[0]), int.parse(parts[1], radix: 16),
        parts.sublist(2).join('-'));
  }

  @override
  String toString() =>
      '${millis.toString().padLeft(15, '0')}-${counter.toRadixString(16).padLeft(5, '0')}-$node';

  @override
  int compareTo(Hlc other) {
    if (millis != other.millis) return millis.compareTo(other.millis);
    if (counter != other.counter) return counter.compareTo(other.counter);
    return node.compareTo(other.node);
  }

  @override
  bool operator ==(Object other) =>
      other is Hlc && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(millis, counter, node);
}

class HlcClock {
  final String node;
  final int Function() now;
  Hlc _last;

  HlcClock(this.node, {int Function()? now})
      : now = now ?? (() => DateTime.now().millisecondsSinceEpoch),
        _last = Hlc(0, 0, node);

  Hlc get last => _last;

  Hlc tick() {
    final wall = now();
    if (wall > _last.millis) {
      _last = Hlc(wall, 0, node);
    } else {
      _last = Hlc(_last.millis, _last.counter + 1, node);
    }
    return _last;
  }

  void observe(Hlc remote) {
    final wall = now();
    final maxMillis = [wall, _last.millis, remote.millis].reduce((a, b) => a > b ? a : b);
    int counter;
    if (maxMillis == _last.millis && maxMillis == remote.millis) {
      counter = (_last.counter > remote.counter ? _last.counter : remote.counter) + 1;
    } else if (maxMillis == _last.millis) {
      counter = _last.counter + 1;
    } else if (maxMillis == remote.millis) {
      counter = remote.counter + 1;
    } else {
      counter = 0;
    }
    _last = Hlc(maxMillis, counter, node);
  }
}
