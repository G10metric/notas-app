import 'package:flutter/material.dart';

import 'services.dart';
import 'ui/home.dart';
import 'widget/widget_apps.dart';
import 'widget/widget_bridge.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final services = await AppServices.init();
  final widgetSync = WidgetSync(services.repo)..attach();
  await widgetSync.ingestQueue();
  runApp(NotasApp(widgetSync: widgetSync));
}

/// Ponto de entrada da janela de edição rápida do widget (Android).
@pragma('vm:entry-point')
Future<void> quickEditMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppServices.init(withSync: false);
  final args = await WidgetBridge.launchArgs();
  await WidgetSync(AppServices.instance.repo).ingestQueue();
  runApp(QuickEditApp(noteId: args['note'] as String? ?? ''));
}

/// Ponto de entrada da tela de configuração do widget (Android).
@pragma('vm:entry-point')
Future<void> widgetConfigMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppServices.init(withSync: false);
  final args = await WidgetBridge.launchArgs();
  runApp(WidgetConfigApp(widgetId: args['widgetId'] as int? ?? 0));
}

class NotasApp extends StatefulWidget {
  final WidgetSync widgetSync;
  const NotasApp({super.key, required this.widgetSync});

  @override
  State<NotasApp> createState() => _NotasAppState();
}

class _NotasAppState extends State<NotasApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final s = AppServices.instance;
    if (state == AppLifecycleState.resumed) {
      // Outras engines (widget/edição rápida) podem ter gravado operações.
      s.repo.refreshFromStore().then((_) => widget.widgetSync.ingestQueue());
      s.sync?.syncAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = AppServices.instance.theme;
    return ListenableBuilder(
      listenable: theme,
      builder: (context, _) => MaterialApp(
        title: 'Notas',
        debugShowCheckedModeBanner: false,
        theme: theme.build(Brightness.light),
        darkTheme: theme.build(Brightness.dark),
        themeMode: theme.mode,
        home: const HomePage(),
      ),
    );
  }
}
