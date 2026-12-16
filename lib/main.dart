import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zero_trust_tasks/app/app_gate.dart';
import 'package:zero_trust_tasks/core/services/notification_service.dart';
import 'package:zero_trust_tasks/globals/providers.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zero_trust_tasks/sharing/shared_lists.dart';

/// Store name stays "Zero-Trust Tasks"; the launcher shows "ZT Tasks".
const tasksAppConfig = ZtAppConfig(appId: 'tasks', displayName: 'Zero-Trust Tasks');

Future<void> main() => ztRunApp(
  config: tasksAppConfig,
  beforeStart: () => dotenv.load(fileName: '.env'),
  server: () => ZtServer.fromEnv(dotenv.env),
  overrides: [
    // Shared lists: only owners rename a list (enforced by the server too).
    ztSpacePolicyProvider.overrideWithValue(tasksSpacePolicy),
  ],
  prepare: () async {
    final prefs = await SharedPreferences.getInstance();
    await NotificationService.instance.init();
    return [sharedPreferencesProvider.overrideWithValue(prefs)];
  },
  onStartupError: (error) => StartupErrorApp(errorMessage: error.toString()),
  app: const ZeroTrustTasksApp(),
);

class ZeroTrustTasksApp extends StatelessWidget {
  const ZeroTrustTasksApp({super.key, this.home = const AppGate()});

  final Widget home;

  @override
  Widget build(BuildContext context) {
    return ZtAppFrame(
      title: 'ZT Tasks', // on-device task switcher label
      debugShowCheckedModeBanner: false,
      localizationsDelegates: const [AppL10n.delegate],
      home: home,
    );
  }
}

class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({super.key, required this.errorMessage});

  final String errorMessage;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Text('Startup aborted: $errorMessage', textAlign: TextAlign.center),
          ),
        ),
      ),
    );
  }
}
