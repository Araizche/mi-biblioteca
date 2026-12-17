import 'dart:io';
import 'package:flutter/material.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import 'store.dart';
import 'library_screen.dart';
import 'sync.dart';
import 'services.dart';
import 'background.dart';

final navKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true); // la X minimiza en vez de cerrar
  }
  await store.load();
  store.onChange = syncSvc.schedule;
  syncSvc.start();
  bookTr.restore(); // retoma las traducciones que quedaron pendientes
  bg.start();
  runApp(const App());
}

class App extends StatefulWidget {
  const App({super.key});
  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> with WidgetsBindingObserver, WindowListener, TrayListener {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isWindows) {
      windowManager.addListener(this);
      trayManager.addListener(this);
      _initTray();
    }
  }
  // Icono junto al reloj (bandeja del sistema)
  Future<void> _initTray() async {
    try {
      await trayManager.setIcon('assets/tray.ico');
      await trayManager.setToolTip('Mi Librería');
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'open', label: 'Abrir Mi Librería'),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: 'Cerrar por completo'),
      ]));
    } catch (_) {}
  }
  Future<void> _showWin() async {
    await windowManager.show();
    await windowManager.restore();
    await windowManager.focus();
  }
  @override
  void onTrayIconMouseDown() => _showWin();
  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();
  @override
  void onTrayMenuItemClick(MenuItem item) async {
    if (item.key == 'open') { _showWin(); }
    if (item.key == 'quit') { await trayManager.destroy(); await windowManager.destroy(); }
  }
  @override
  void dispose() {
    if (Platform.isWindows) { windowManager.removeListener(this); trayManager.removeListener(this); }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
  // Windows: al pulsar la X, la ventana se oculta junto al reloj y las traducciones siguen
  @override
  void onWindowClose() async { await windowManager.hide(); }
  // Al volver a abrir la app, sincroniza
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) { if (state == AppLifecycleState.resumed) syncSvc.kick(); }

  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorKey: navKey,
        title: 'Mi Biblioteca',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: const LibraryScreen(),
      );
}
