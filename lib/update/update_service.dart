import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// Repositório público onde ficam os releases do app.
const String kUpdateRepo = 'G10metric/notas-app';

/// Informações de um release publicado no GitHub.
class AppRelease {
  final String version;
  final String notes;
  final String pageUrl;

  /// URL do APK (Android) ou do zip (macOS) correspondente a esta plataforma.
  final String? assetUrl;
  final String? assetName;
  final int assetSize;

  AppRelease({
    required this.version,
    required this.notes,
    required this.pageUrl,
    required this.assetUrl,
    required this.assetName,
    required this.assetSize,
  });
}

/// Resultado de uma verificação de atualização.
class UpdateCheck {
  final String currentVersion;
  final AppRelease? latest;
  final bool updateAvailable;
  UpdateCheck(this.currentVersion, this.latest, this.updateAvailable);
}

/// Verifica, baixa e instala atualizações a partir dos releases do GitHub.
class UpdateService {
  static const _installer = MethodChannel('dev.pessoal.notas/installer');

  /// Versão atual do app (ex.: "1.1.0").
  static Future<String> currentVersion() async {
    final info = await PackageInfo.fromPlatform();
    return info.version;
  }

  /// Consulta o último release e decide se há atualização para esta plataforma.
  static Future<UpdateCheck> check() async {
    final current = await currentVersion();
    final res = await http
        .get(
          Uri.parse('https://api.github.com/repos/$kUpdateRepo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('GitHub respondeu ${res.statusCode}');
    }
    final j = jsonDecode(res.body) as Map<String, Object?>;
    final tag = (j['tag_name'] as String? ?? '').replaceFirst(RegExp('^v'), '');
    final notes = j['body'] as String? ?? '';
    final pageUrl = j['html_url'] as String? ?? '';
    final assets = (j['assets'] as List? ?? []).cast<Map<String, Object?>>();

    bool wantApk = Platform.isAndroid;
    Map<String, Object?>? pick;
    for (final a in assets) {
      final name = (a['name'] as String? ?? '').toLowerCase();
      if (wantApk && name.endsWith('.apk')) {
        // Prefere o APK universal; cai para qualquer .apk se não houver.
        if (pick == null || name.contains('completo') || name.contains('universal')) {
          pick = a;
        }
      } else if (!wantApk && name.endsWith('.zip') && name.contains('mac')) {
        pick = a;
      }
    }

    final release = AppRelease(
      version: tag,
      notes: notes,
      pageUrl: pageUrl,
      assetUrl: pick?['browser_download_url'] as String?,
      assetName: pick?['name'] as String?,
      assetSize: (pick?['size'] as num?)?.toInt() ?? 0,
    );
    return UpdateCheck(current, release, _isNewer(tag, current));
  }

  /// Baixa o arquivo do release, informando o progresso (0..1).
  static Future<File> download(
    AppRelease release, {
    void Function(double progress)? onProgress,
  }) async {
    final url = release.assetUrl;
    if (url == null) throw Exception('Nenhum arquivo para esta plataforma.');
    final dir = Platform.isAndroid
        ? (await getExternalCacheDirectories())!.first
        : await _downloadsDir();
    final file = File('${dir.path}/${release.assetName}');

    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req);
      if (resp.statusCode != 200) {
        throw Exception('Download falhou (${resp.statusCode}).');
      }
      final total = resp.contentLength ?? release.assetSize;
      final sink = file.openWrite();
      int received = 0;
      await for (final chunk in resp.stream) {
        received += chunk.length;
        sink.add(chunk);
        if (total > 0) onProgress?.call(received / total);
      }
      await sink.close();
      return file;
    } finally {
      client.close();
    }
  }

  /// Dispara a instalação do APK baixado (Android). Preserva os dados do app
  /// porque o novo APK é assinado com a mesma chave.
  static Future<void> installApk(File apk) async {
    await _installer.invokeMethod('install', {'path': apk.path});
  }

  /// No macOS, abre o Finder na pasta do arquivo baixado para o usuário
  /// substituir o app manualmente (build sem assinatura não se auto-atualiza).
  static Future<void> revealInFinder(File file) async {
    await Process.run('open', ['-R', file.path]);
  }

  static Future<Directory> _downloadsDir() async {
    try {
      final d = await getDownloadsDirectory();
      if (d != null) return d;
    } catch (_) {}
    return getApplicationSupportDirectory();
  }

  /// Compara versões semânticas simples (a > b).
  static bool _isNewer(String a, String b) {
    List<int> parse(String v) => v
        .split(RegExp(r'[.+-]'))
        .map((p) => int.tryParse(p) ?? 0)
        .toList();
    final pa = parse(a), pb = parse(b);
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }
}
