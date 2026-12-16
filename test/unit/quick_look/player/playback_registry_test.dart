import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/core/models/file_entry.dart';
import 'package:waydir/core/platform/platform_paths.dart';
import 'package:waydir/core/settings/settings_store.dart';
import 'package:waydir/features/quick_look/generators/generator_page_controller.dart';
import 'package:waydir/features/quick_look/player/in_app_video.dart';
import 'package:waydir/features/quick_look/player/playback_registry.dart';
import 'package:waydir/features/quick_look/player/quick_look_playback_controller.dart';
import 'package:waydir/features/quick_look/player/quick_look_player.dart';

class _RecordingPlayer implements QuickLookPlayer {
  final played = <String>[];
  var stopCount = 0;

  @override
  Future<void> play(String path, double startSeconds) async {
    played.add(path);
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }
}

class _FakeVideo extends InAppVideoPlayer {
  final played = <String>[];

  @override
  Future<double?> durationOf(String path) async => 100;

  @override
  Future<void> play(String path, double startSeconds) async {
    played.add(path);
  }

  @override
  Future<void> cue(String path, double startSeconds) async {}
}

FileEntry _entry(String path) => FileEntry(
  name: p.basename(path),
  path: path,
  type: FileItemType.file,
  size: 1,
  modified: DateTime(2026),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RecordingPlayer player;
  late GeneratorPageController page;
  late QuickLookPlaybackController controller;

  setUp(() {
    player = _RecordingPlayer();
    page = GeneratorPageController();
    controller = QuickLookPlaybackController(player: player);
    PlaybackRegistry.instance.register(controller);
  });

  tearDown(() {
    PlaybackRegistry.instance.unregister(controller);
    controller.dispose();
    page.dispose();
    PlatformPaths.isWindowsOverrideForTesting = null;
  });

  group('PlaybackRegistry.stopForPaths', () {
    test('stops the controller showing a listed file', () {
      controller.sync(_entry('/data/song.mp3'), page, blocked: false);
      final baseline = player.stopCount;

      PlaybackRegistry.instance.stopForPaths(['/data/song.mp3']);

      expect(player.stopCount, baseline + 1);
    });

    test('leaves controllers showing other files alone', () {
      controller.sync(_entry('/data/song.mp3'), page, blocked: false);
      final baseline = player.stopCount;

      PlaybackRegistry.instance.stopForPaths(['/data/other.mp3']);

      expect(player.stopCount, baseline);
    });

    test('is a no-op for an empty path list', () {
      controller.sync(_entry('/data/song.mp3'), page, blocked: false);
      final baseline = player.stopCount;

      PlaybackRegistry.instance.stopForPaths(const []);

      expect(player.stopCount, baseline);
    });

    test('does not stop while a compare diff covers the preview', () {
      controller.sync(_entry('/data/song.mp3'), page, blocked: true);
      final baseline = player.stopCount;

      PlaybackRegistry.instance.stopForPaths(['/data/song.mp3']);

      expect(player.stopCount, baseline);
    });

    test('matches paths case-insensitively on Windows', () {
      PlatformPaths.isWindowsOverrideForTesting = true;
      controller.sync(_entry(r'C:\Music\SONG.mp3'), page, blocked: false);
      final baseline = player.stopCount;

      PlaybackRegistry.instance.stopForPaths([r'c:\music\song.mp3']);

      expect(player.stopCount, baseline + 1);
    });

    test('only stops registered controllers', () {
      final otherPlayer = _RecordingPlayer();
      final other = QuickLookPlaybackController(player: otherPlayer);
      PlaybackRegistry.instance.register(other);
      controller.sync(_entry('/data/song.mp3'), page, blocked: false);
      other.sync(_entry('/data/song.mp3'), page, blocked: false);
      final baseline = player.stopCount;
      final otherBaseline = otherPlayer.stopCount;

      PlaybackRegistry.instance.unregister(other);
      PlaybackRegistry.instance.stopForPaths(['/data/song.mp3']);

      expect(player.stopCount, baseline + 1);
      expect(otherPlayer.stopCount, otherBaseline);
      other.dispose();
    });

    test('stops every controller showing a listed file', () {
      final otherPlayer = _RecordingPlayer();
      final other = QuickLookPlaybackController(player: otherPlayer);
      PlaybackRegistry.instance.register(other);
      controller.sync(_entry('/data/a.mp3'), page, blocked: false);
      other.sync(_entry('/data/b.mp3'), page, blocked: false);
      final baseline = player.stopCount;
      final otherBaseline = otherPlayer.stopCount;

      PlaybackRegistry.instance.stopForPaths(['/data/a.mp3', '/data/b.mp3']);

      expect(player.stopCount, baseline + 1);
      expect(otherPlayer.stopCount, otherBaseline + 1);
      other.dispose();
    });
  });

  group('PlaybackRegistry dialogs', () {
    late _FakeVideo video;
    late GeneratorPageController videoPage;
    late QuickLookPlaybackController panel;

    Future<void> dwell() =>
        Future<void>.delayed(const Duration(milliseconds: 400));

    setUp(() {
      video = _FakeVideo();
      videoPage = GeneratorPageController();
      panel = QuickLookPlaybackController(video: video);
      PlaybackRegistry.instance.register(panel, panel: true);
    });

    tearDown(() async {
      PlaybackRegistry.instance.unregister(panel);
      panel.dispose();
      await video.dispose();
      videoPage.dispose();
    });

    test('an open dialog pauses the panel until a click', () async {
      panel.sync(_entry('/data/a.mp4'), videoPage, blocked: false);
      await dwell();
      expect(panel.state.value, PlaybackState.playing);

      PlaybackRegistry.instance.dialogOpened();
      expect(panel.state.value, PlaybackState.paused);

      PlaybackRegistry.instance.dialogClosed();
      expect(panel.state.value, PlaybackState.paused);
      panel.togglePause();
      expect(panel.state.value, PlaybackState.playing);
    });

    test('a file reached while the dialog is open never autoplays', () async {
      PlaybackRegistry.instance.dialogOpened();
      panel.sync(_entry('/data/b.mp4'), videoPage, blocked: false);
      PlaybackRegistry.instance.dialogClosed();
      await dwell();
      expect(video.played, isEmpty);
      expect(panel.state.value, PlaybackState.paused);

      panel.sync(_entry('/data/c.mp4'), videoPage, blocked: false);
      await dwell();
      expect(video.played, ['/data/c.mp4']);
    });

    test('a panel registered while a dialog is open starts paused', () async {
      PlaybackRegistry.instance.unregister(panel);
      PlaybackRegistry.instance.dialogOpened();
      PlaybackRegistry.instance.register(panel, panel: true);
      panel.sync(_entry('/data/a.mp4'), videoPage, blocked: false);
      await dwell();
      PlaybackRegistry.instance.dialogClosed();
      expect(video.played, isEmpty);
    });

    test('the dialog itself keeps playing', () async {
      final dialogVideo = _FakeVideo();
      final dialog = QuickLookPlaybackController(video: dialogVideo);
      PlaybackRegistry.instance.dialogOpened();
      PlaybackRegistry.instance.register(dialog);
      dialog.sync(_entry('/data/a.mp4'), videoPage, blocked: false);
      await dwell();
      expect(dialog.state.value, PlaybackState.playing);

      PlaybackRegistry.instance.dialogClosed();
      PlaybackRegistry.instance.unregister(dialog);
      dialog.dispose();
      await dialogVideo.dispose();
    });
  });

  group('PlaybackRegistry mute', () {
    tearDown(() => SettingsStore.instance.quickLookMuteAudio.value = false);

    test('applies the mute setting on register and on change', () {
      SettingsStore.instance.quickLookMuteAudio.value = true;
      final video = _MuteRecordingVideo();
      final other = QuickLookPlaybackController(video: video);
      PlaybackRegistry.instance.register(other);
      expect(video.muted, [true]);

      SettingsStore.instance.quickLookMuteAudio.value = false;
      expect(video.muted, [true, false]);

      PlaybackRegistry.instance.unregister(other);
      SettingsStore.instance.quickLookMuteAudio.value = true;
      expect(video.muted, [true, false]);
      other.dispose();
    });
  });
}

class _MuteRecordingVideo extends InAppVideoPlayer {
  final muted = <bool>[];

  @override
  Future<void> setMuted(bool muted) async {
    this.muted.add(muted);
  }
}
