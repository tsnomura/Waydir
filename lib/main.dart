import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'ui/window/window.dart';
import 'app/app_info.dart';
import 'app/app_tutorial_window_app.dart';
import 'app/launch_args.dart';
import 'app/quick_look_window_app.dart';
import 'app/waydir_app.dart';
import 'core/archive/archive_temp.dart';
import 'core/fs/fs_backend.dart';
import 'core/fs/fs_worker_pool.dart';
import 'core/fs/local_fs.dart';
import 'core/fs/sftp_fs.dart';
import 'core/keyboard/key_trace.dart';
import 'core/logging/app_logger.dart';
import 'core/platform/app_activity.dart';
import 'core/settings/settings_store.dart';
import 'core/update/update_store.dart';
import 'features/launchers/launcher_registry.dart';
import 'features/navigation/sidebar_store.dart';
import 'features/plugins/plugin_settings_store.dart';
import 'features/plugins/plugin_store.dart';
import 'features/quick_look/diff/diff_command_registry.dart';
import 'features/quick_look/generators/generator_registry.dart';
import 'features/quick_look/player/player_registry.dart';
import 'features/tags/tag_store.dart';
import 'i18n/strings.g.dart';
import 'ui/theme/app_theme_registry.dart';
import 'ui/theme/motion.dart';

void main(List<String> args) async {
  runZonedGuarded(
    () async {
      WaydirWidgetsBinding.ensureInitialized();
      AppActivity.instance.attach();
      fvp.registerWith(
        options: Platform.isLinux
            ? {
                'fastSeek': true,
                'player': {'audio.renderer': 'ALSA'},
              }
            : <String, Object>{'fastSeek': true},
      );

      LaunchArgs.parse(args);
      if (LaunchArgs.options.showHelp) {
        stdout.write(await rootBundle.loadString(LaunchArgs.helpAsset));
        exit(0);
      }
      if (LaunchArgs.options.showVersion) {
        await AppInfo.init();
        stdout.writeln(AppInfo.cliVersion);
        exit(0);
      }

      await AppLogger.instance.init();
      await KeyTrace.startFromEnvironment();

      FlutterError.onError = (details) {
        log.error('flutter', details.exceptionAsString(), stack: details.stack);
        FlutterError.presentError(details);
      };

      PlatformDispatcher.instance.onError = (error, stack) {
        log.error('platform', '$error', stack: stack);

        return true;
      };

      LocaleSettings.useDeviceLocale();
      try {
        await initializeDateFormatting();
      } catch (e, st) {
        log.warn(
          'i18n',
          'date formatting initialization failed',
          error: e,
          stack: st,
        );
      }
      FsBackendRegistry.registerLocal(const LocalFs());
      FsBackendRegistry.register(const SftpFs());
      unawaited(FsWorkerPool.instance.ensureStarted());
      final quickLookPath = LaunchArgs.options.quickLookPath;
      if (quickLookPath != null) {
        await _runQuickLookWindow(quickLookPath);

        return;
      }
      if (LaunchArgs.options.isAppTutorialWindow) {
        await _runAppTutorialWindow();

        return;
      }
      unawaited(Future(ArchiveTemp.startSession));
      await AppThemeRegistry.instance.load();
      await SettingsStore.instance.load();
      await SidebarStore.instance.load();
      await PluginSettingsStore.instance.load(SettingsStore.instance.db);
      await TagStore.instance.load(SettingsStore.instance.db);
      await AppInfo.init();
      const fakeVersion = String.fromEnvironment('WAYDIR_FAKE_VERSION');
      UpdateStore.init(
        currentVersion: fakeVersion.isNotEmpty
            ? fakeVersion
            : AppInfo.version.value,
      );
      unawaited(UpdateStore.instance.checkOnStartup());
      unawaited(PluginStore.instance.loadAll());
      unawaited(GeneratorRegistry.instance.load());
      unawaited(LauncherRegistry.instance.load());
      unawaited(DiffCommandRegistry.instance.load());
      unawaited(PlayerRegistry.instance.load());
      runApp(TranslationProvider(child: const WaydirApp()));

      if (isWindowChromeSupported) {
        const minSize = Size(700, 450);
        appWindow.minSize = minSize;
        final settings = SettingsStore.instance;
        appWindow.size = Size(
          settings.windowWidth.value.clamp(minSize.width, double.infinity),
          settings.windowHeight.value.clamp(minSize.height, double.infinity),
        );
        appWindow.alignment = Alignment.center;
        appWindow.title = t.app.title;
        appWindow.show();
        if (settings.windowMaximized.value) appWindow.maximize();
      }
    },
    (error, stack) {
      log.error('zone', '$error', stack: stack);
    },
  );
}

Future<void> _runQuickLookWindow(String path) async {
  await AppThemeRegistry.instance.load();
  await SettingsStore.instance.load();
  await GeneratorRegistry.instance.load();
  unawaited(PlayerRegistry.instance.load());
  runApp(TranslationProvider(child: QuickLookWindowApp(path: path)));

  if (isWindowChromeSupported) {
    const minSize = Size(420, 320);
    appWindow.minSize = minSize;
    appWindow.size = const Size(960, 720);
    appWindow.alignment = Alignment.center;
    appWindow.title = p.basename(path);
    appWindow.show();
  }
}

Future<void> _runAppTutorialWindow() async {
  await AppThemeRegistry.instance.load();
  await SettingsStore.instance.load();
  runApp(TranslationProvider(child: const AppTutorialWindowApp()));

  if (isWindowChromeSupported) {
    const minSize = Size(640, 420);
    appWindow.minSize = minSize;
    appWindow.size = const Size(960, 760);
    appWindow.alignment = Alignment.center;
    appWindow.title = t.help.title;
    appWindow.show();
  }
}
