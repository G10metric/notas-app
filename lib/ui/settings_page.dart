import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services.dart';
import '../sync/sync_service.dart';
import '../update/update_ui.dart';
import 'color_picker.dart';
import 'sync_indicator.dart';
import 'theme.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppServices.instance;
    final theme = services.theme;
    final sync = services.sync;
    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: ListenableBuilder(
        listenable: Listenable.merge([theme, if (sync != null) sync]),
        builder: (context, _) {
          final dark = Theme.of(context).brightness == Brightness.dark;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('Aparência', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.system, label: Text('Sistema'), icon: Icon(Icons.brightness_auto)),
                  ButtonSegment(value: ThemeMode.light, label: Text('Claro'), icon: Icon(Icons.light_mode)),
                  ButtonSegment(value: ThemeMode.dark, label: Text('Escuro'), icon: Icon(Icons.dark_mode)),
                ],
                selected: {theme.mode},
                onSelectionChanged: (s) => theme.update((t) => t.mode = s.first),
              ),
              const SizedBox(height: 16),
              Text('Tema', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final p in presets)
                  ChoiceChip(
                    avatar: CircleAvatar(backgroundColor: p.accent, radius: 8),
                    label: Text(p.name),
                    selected: theme.presetId == p.id,
                    onSelected: (_) => theme.update((t) => t.presetId = p.id),
                  ),
              ]),
              const SizedBox(height: 16),
              Text('Personalizar (modo ${dark ? 'escuro' : 'claro'} atual)', style: Theme.of(context).textTheme.labelLarge),
              _colorTile(context, 'Cor de destaque', theme.customAccent ?? theme.preset.accent,
                  (c) => theme.update((t) => t.customAccent = c)),
              _colorTile(context, 'Fundo', Theme.of(context).colorScheme.surface,
                  (c) => theme.update((t) => dark ? t.customDarkBg = c : t.customLightBg = c)),
              _colorTile(context, 'Texto', Theme.of(context).colorScheme.onSurface,
                  (c) => theme.update((t) => dark ? t.customDarkText = c : t.customLightText = c)),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(onPressed: theme.resetCustom, child: const Text('Restaurar cores do tema')),
              ),
              const Divider(height: 32),
              Text('Sincronização', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (sync != null) ...[
                const SyncIndicator(),
                if (sync.lastError != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(sync.lastError!, style: Theme.of(context).textTheme.bodySmall),
                  ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.badge_outlined),
                  title: Text('Este aparelho: ${sync.identity.name}'),
                  subtitle: Text('Impressão digital: ${sync.identity.publicId.substring(0, 12)}…'),
                ),
                for (final d in sync.paired.all)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(sync.visiblePeers.contains(d.id) ? Icons.wifi : Icons.devices_other),
                    title: Text(d.name),
                    subtitle: Text(d.lastSync == 0
                        ? 'Ainda não sincronizado'
                        : 'Última sincronização: ${formatTime(DateTime.fromMillisecondsSinceEpoch(d.lastSync))}'),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: 'Sincronizar agora',
                        icon: const Icon(Icons.sync),
                        onPressed: () => sync.syncWith(d.id),
                      ),
                      IconButton(
                        tooltip: 'Remover pareamento',
                        icon: const Icon(Icons.link_off),
                        onPressed: () => sync.unpair(d.id),
                      ),
                    ]),
                  ),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.qr_code_2),
                    label: const Text('Mostrar QR de pareamento'),
                    onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ShowQrPage())),
                  ),
                  if (Platform.isAndroid || Platform.isIOS)
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Ler QR do Mac'),
                      onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ScanQrPage())),
                    ),
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.keyboard),
                    label: const Text('Inserir código'),
                    onPressed: () => _pairByCode(context),
                  ),
                ]),
              ],
              const Divider(height: 32),
              Text('Atualizações', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.system_update),
                title: const Text('Buscar atualizações'),
                subtitle: const Text('Verifica se há uma versão nova e instala'),
                onTap: () => checkForUpdatesInteractive(context),
              ),
              const Divider(height: 32),
              Text(
                'Seus dados ficam apenas neste aparelho, em banco SQLCipher (AES-256) com chave no '
                '${Platform.isMacOS ? 'Keychain do macOS' : 'Android Keystore'}. Mídias são cifradas com AES-256-GCM. '
                'A sincronização é direta entre aparelhos pareados, sem servidor.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _pairByCode(BuildContext context) async {
    final controller = TextEditingController();
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    if (clip?.text != null &&
        (PairingInvite.parseManual(clip!.text!) != null ||
            PairingInvite.tryParse(clip.text!) != null)) {
      controller.text = clip.text!;
    }
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Inserir código de pareamento'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
            'Digite ou cole o código mostrado no outro aparelho '
            '(Ajustes → Mostrar QR de pareamento → Copiar código). '
            'Os dois precisam estar na mesma rede Wi-Fi.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            minLines: 2,
            maxLines: 4,
            autofocus: true,
            decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Código de pareamento'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Parear')),
        ],
      ),
    );
    if (confirmed != true) return;
    final text = controller.text.trim();
    final manual = PairingInvite.parseManual(text);
    final inv = PairingInvite.tryParse(text);
    if (manual == null && inv == null) {
      messenger.showSnackBar(const SnackBar(content: Text('Código inválido.')));
      return;
    }
    messenger.showSnackBar(const SnackBar(content: Text('Pareando…')));
    try {
      if (inv != null) {
        await AppServices.instance.sync!.acceptInvite(inv);
      } else {
        await AppServices.instance.sync!.acceptManual(manual!.ip, manual.port, manual.secret);
      }
      messenger.showSnackBar(const SnackBar(content: Text('Pareado e sincronizado!')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Falhou: $e')));
    }
  }

  Widget _colorTile(BuildContext context, String label, Color current, void Function(Color?) onPick) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        trailing: CircleAvatar(backgroundColor: current, radius: 12),
        onTap: () async {
          final c = await pickColor(context, title: label);
          if (c != null) onPick(c.color);
        },
      );
}

class ShowQrPage extends StatefulWidget {
  const ShowQrPage({super.key});
  @override
  State<ShowQrPage> createState() => _ShowQrPageState();
}

class _ShowQrPageState extends State<ShowQrPage> {
  PairingInvite? invite;
  String? pairedName;

  SyncService get sync => AppServices.instance.sync!;

  @override
  void initState() {
    super.initState();
    sync.onPaired = (d) {
      if (mounted) setState(() => pairedName = d.name);
    };
    sync.createInvite().then((i) => setState(() => invite = i));
  }

  @override
  void dispose() {
    sync.onPaired = null;
    sync.cancelInvite();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Parear aparelho')),
      body: Center(
        child: pairedName != null
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.check_circle, color: Colors.green, size: 72),
                const SizedBox(height: 12),
                Text('Pareado com $pairedName', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 12),
                FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Concluir')),
              ])
            : invite == null
                ? const CircularProgressIndicator()
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      color: Colors.white,
                      padding: const EdgeInsets.all(16),
                      child: QrImageView(data: invite!.encode(), size: 280),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                        'No celular: Ajustes → Ler QR do Mac.\n'
                        'Em outro Mac: Ajustes → Inserir código.\n'
                        'Os dois precisam estar na mesma rede Wi-Fi.',
                        textAlign: TextAlign.center),
                    if (invite!.manualCode() != null) ...[
                      const SizedBox(height: 16),
                      const Text('Código para digitar no outro Mac:',
                          style: TextStyle(fontSize: 13)),
                      const SizedBox(height: 6),
                      SelectableText(
                        invite!.manualCode()!,
                        style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 20,
                            letterSpacing: 2,
                            fontWeight: FontWeight.w600),
                      ),
                    ],
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('Copiar código'),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: invite!.manualCode() ?? invite!.encode()));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Código copiado. Cole no outro aparelho.')),
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                    Text('Código válido por 5 minutos, uso único. Porta ${invite!.port}.',
                        style: Theme.of(context).textTheme.bodySmall),
                  ]),
      ),
    );
  }
}

class ScanQrPage extends StatefulWidget {
  const ScanQrPage({super.key});
  @override
  State<ScanQrPage> createState() => _ScanQrPageState();
}

class _ScanQrPageState extends State<ScanQrPage> {
  bool busy = false;
  String? message;

  Future<void> _onDetect(BarcodeCapture cap) async {
    if (busy) return;
    for (final b in cap.barcodes) {
      final inv = b.rawValue == null ? null : PairingInvite.tryParse(b.rawValue!);
      if (inv == null) continue;
      setState(() {
        busy = true;
        message = 'Pareando com ${inv.name}…';
      });
      try {
        await AppServices.instance.sync!.acceptInvite(inv);
        if (!mounted) return;
        setState(() => message = 'Pareado e sincronizado com ${inv.name}!');
        await Future<void>.delayed(const Duration(seconds: 1));
        if (mounted) Navigator.pop(context);
      } catch (e) {
        if (mounted) {
          setState(() {
            busy = false;
            message = 'Falhou: $e';
          });
        }
      }
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ler QR de pareamento')),
      body: Column(children: [
        Expanded(child: MobileScanner(onDetect: _onDetect)),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(message ?? 'Aponte para o QR exibido no Mac (Ajustes → Mostrar QR de pareamento).'),
        ),
      ]),
    );
  }
}
