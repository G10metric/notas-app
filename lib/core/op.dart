import 'hlc.dart';

/// Operação atômica do CRDT: define o valor de um campo de uma entidade.
/// Entidades: pastas (f_), notas (n_) e blocos (b_).
class Op {
  final String node;
  final int seq;
  final Hlc hlc;
  final String entity;
  final String field;
  final Object? value;

  /// HLC do valor que esta operação sobrescreveu localmente (para detectar
  /// edições concorrentes em campos de conteúdo).
  final String? prev;

  Op({
    required this.node,
    required this.seq,
    required this.hlc,
    required this.entity,
    required this.field,
    required this.value,
    this.prev,
  });

  String get id => '$node:$seq';

  Map<String, Object?> toJson() => {
        'n': node,
        'q': seq,
        'h': hlc.toString(),
        'e': entity,
        'f': field,
        'v': value,
        if (prev != null) 'p': prev,
      };

  factory Op.fromJson(Map<String, Object?> j) => Op(
        node: j['n'] as String,
        seq: j['q'] as int,
        hlc: Hlc.parse(j['h'] as String),
        entity: j['e'] as String,
        field: j['f'] as String,
        value: j['v'],
        prev: j['p'] as String?,
      );
}
