import 'package:flutter/material.dart';

import '../services.dart';
import '../sync/sync_service.dart';
import 'settings_page.dart';

String formatTime(DateTime t) {
  final now = DateTime.now();
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (now.year == t.year && now.month == t.month && now.day == t.day) return 'hoje, $hm';
  return '${t.day.toString().padLeft(2, '0')}/${t.month.toString().padLeft(2, '0')} $hm';
}

/// Indicador visível de status e da última sincronização.
class SyncIndicator extends StatelessWidget {
  final bool compact;
  const SyncIndicator({super.key, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final sync = AppServices.instance.sync;
    if (sync == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final (icon, color, label) = switch (sync.status) {
          SyncStatus.syncing => (Icons.sync, Colors.blue, 'Sincronizando…'),
          SyncStatus.error => (Icons.sync_problem, Colors.orange, 'Erro na sincronização'),
          SyncStatus.off => (Icons.sync_disabled, Colors.grey, 'Sincronização desligada'),
          SyncStatus.idle => sync.paired.all.isEmpty
              ? (Icons.link_off, Colors.grey, 'Nenhum aparelho pareado')
              : (Icons.check_circle_outline, Colors.green,
                  sync.lastSync == null ? 'Aguardando aparelho' : 'Sincronizado ${formatTime(sync.lastSync!)}'),
        };
        final tooltip = sync.status == SyncStatus.error && sync.lastError != null
            ? sync.lastError!
            : '$label\nAparelhos visíveis: ${sync.visiblePeers.length}';
        return Tooltip(
          message: tooltip,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsPage())),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 16, color: color),
                if (!compact) ...[
                  const SizedBox(width: 6),
                  Flexible(child: Text(label, style: Theme.of(context).textTheme.bodySmall, overflow: TextOverflow.ellipsis)),
                ],
              ]),
            ),
          ),
        );
      },
    );
  }
}
