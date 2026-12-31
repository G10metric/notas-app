import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'update_service.dart';

/// Verifica atualizações mostrando feedback ao usuário.
Future<void> checkForUpdatesInteractive(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  );
  UpdateCheck result;
  try {
    result = await UpdateService.check();
  } catch (e) {
    if (context.mounted) Navigator.of(context).pop();
    messenger.showSnackBar(SnackBar(content: Text('Não foi possível verificar: $e')));
    return;
  }
  if (!context.mounted) return;
  Navigator.of(context).pop();

  if (!result.updateAvailable || result.latest == null) {
    messenger.showSnackBar(
      SnackBar(content: Text('Você já está na versão mais recente (${result.currentVersion}).')),
    );
    return;
  }

  await showDialog<void>(
    context: context,
    builder: (_) => _UpdateDialog(current: result.currentVersion, release: result.latest!),
  );
}

class _UpdateDialog extends StatefulWidget {
  final String current;
  final AppRelease release;
  const _UpdateDialog({required this.current, required this.release});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  double? _progress;
  String? _error;

  Future<void> _run() async {
    final r = widget.release;
    if (r.assetUrl == null) {
      // Sem arquivo para esta plataforma: abre a página do release.
      await launchUrl(Uri.parse(r.pageUrl), mode: LaunchMode.externalApplication);
      if (mounted) Navigator.pop(context);
      return;
    }
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      final file = await UpdateService.download(r, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      if (Platform.isAndroid) {
        await UpdateService.installApk(file);
        if (mounted) Navigator.pop(context);
      } else {
        await UpdateService.revealInFinder(file);
        if (mounted) {
          Navigator.pop(context);
          showDialog<void>(
            context: context,
            builder: (_) => AlertDialog(
              title: const Text('Download concluído'),
              content: Text(
                'O arquivo ${r.assetName} foi baixado e o Finder abriu na pasta dele.\n\n'
                'Para atualizar: descompacte o zip e substitua o notas.app atual pelo novo. '
                'Suas notas são preservadas. Na primeira abertura, clique com o botão direito '
                'no app e escolha Abrir.',
              ),
              actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Entendi'))],
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release;
    final downloading = _progress != null && _error == null;
    final sizeMb = r.assetSize > 0 ? ' (${(r.assetSize / 1048576).toStringAsFixed(0)} MB)' : '';
    return AlertDialog(
      title: Text('Atualização disponível: ${r.version}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Versão atual: ${widget.current}'),
            if (r.notes.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text('Novidades:', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(r.notes.trim()),
            ],
            if (downloading) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 4),
              Text('Baixando… ${((_progress ?? 0) * 100).toStringAsFixed(0)}%'),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: downloading ? null : () => Navigator.pop(context),
          child: const Text('Agora não'),
        ),
        FilledButton(
          onPressed: downloading ? null : _run,
          child: Text(Platform.isAndroid ? 'Baixar e instalar$sizeMb' : 'Baixar$sizeMb'),
        ),
      ],
    );
  }
}
