import 'package:flutter/material.dart';

import 'services.dart';
import 'ui/home.dart';
import 'widget/widget_apps.dart';
import 'widget/widget_bridge.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final services = await AppServices.init();
    final widgetSync = WidgetSync(services.repo)..attach();
    await widgetSync.ingestQueue();
    runApp(NotasApp(widgetSync: widgetSync));
  } catch (e, st) {
    runApp(StartupErrorApp(error: '$e', details: '$st'));
  }
}

/// Tela de erro exibida quando a inicialização falha, para não abrir em branco.
class StartupErrorApp extends StatelessWidget {
  final String error;
  final String details;
  const StartupErrorApp({super.key, required this.error, required this.details});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Falha ao iniciar o app',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                SelectableText(error),
                const SizedBox(height: 12),
                Expanded(child: SingleChildScrollView(child: SelectableText(details))),
              ],
            ),
          ),
        ),
      ),
    );
  }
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
        title: 'Giometric Notes',
        debugShowCheckedModeBanner: false,
        theme: theme.build(Brightness.light),
        darkTheme: theme.build(Brightness.dark),
        themeMode: theme.mode,
        home: const HomePage(),
      ),
    );
  }
}
