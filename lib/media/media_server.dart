import 'dart:io';

import '../data/secrets.dart';
import 'media_store.dart';

/// Servidor HTTP apenas em 127.0.0.1 que decifra mídias sob demanda para o
/// player de vídeo (suporta Range). Exige um token aleatório por execução.
class MediaServer {
  final MediaStore store;
  HttpServer? _server;
  final String _token = Secrets.randomB64(24);

  MediaServer(this.store);

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Uri url(String mediaId) =>
      Uri.parse('http://127.0.0.1:${_server!.port}/$_token/$mediaId');

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final seg = req.uri.pathSegments;
      if (seg.length != 2 || seg[0] != _token || !store.has(seg[1])) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final id = seg[1];
      final meta = await store.meta(id);
      var start = 0;
      var end = meta.size;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      res.headers.contentType = ContentType.parse(meta.mime);
      res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      if (range != null && range.startsWith('bytes=')) {
        final parts = range.substring(6).split('-');
        start = int.tryParse(parts[0]) ?? 0;
        if (parts.length > 1 && parts[1].isNotEmpty) end = int.parse(parts[1]) + 1;
        if (end > meta.size) end = meta.size;
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/${meta.size}');
      }
      res.contentLength = end - start;
      if (req.method != 'HEAD') {
        const step = 512 * 1024;
        for (var p = start; p < end; p += step) {
          final e = p + step < end ? p + step : end;
          res.add(await store.readRange(id, p, e));
          await res.flush();
        }
      }
      await res.close();
    } catch (_) {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> stop() async => _server?.close(force: true);
}
