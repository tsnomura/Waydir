import 'package:flutter/material.dart';
import 'package:signals/signals_flutter.dart';
import 'package:video_player/video_player.dart';

import '../../i18n/strings.g.dart';
import '../../ui/icons/waydir_icons.dart';
import '../../ui/theme/app_theme.dart';
import '../../core/models/file_entry.dart';
import '../../ui/theme/app_text_styles.dart';
import 'generators/generator_def.dart';
import 'generators/generator_page_controller.dart';
import 'generators/generator_preview.dart';
import 'generators/generator_registry.dart';
import 'player/in_app_video.dart';
import 'player/playback_math.dart';
import 'player/quick_look_playback_controller.dart';
import 'quick_look_common.dart';

/// The in-app picture for a local video: the [VideoPlayer] texture owned by
/// [InAppVideoPlayer], with the same time-page bar the thumbnail previews
/// use. Every playback decision (when to start, stop, or seek) is made by
/// the Quick Look playback controller; this widget only mirrors what it
/// loaded.
class VideoPreview extends StatefulWidget {
  final QuickLookPlaybackController playback;
  final String path;
  final GeneratorPageController page;

  const VideoPreview({
    super.key,
    required this.playback,
    required this.path,
    required this.page,
  });

  @override
  State<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<VideoPreview> {
  @override
  Widget build(BuildContext context) {
    widget.page.pageCount = InAppVideoPlayer.pageCount;

    return SignalBuilder(
      builder: (context) {
        final video = widget.playback.video;
        final controller = video.current.value;
        final paused = widget.playback.state.value == PlaybackState.paused;

        return Container(
          color: AppColors.bg,
          alignment: Alignment.center,
          child: Stack(
            children: [
              if (controller != null && controller.value.isInitialized)
                Positioned.fill(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: controller.value.aspectRatio,
                      child: VideoPlayer(controller),
                    ),
                  ),
                )
              else if (video.failed.value)
                Positioned.fill(
                  child: QlCentered(
                    icon: WaydirIconsRegular.file,
                    message: t.quickLook.videoLoadFailed,
                  ),
                )
              else if (!paused)
                const Positioned.fill(child: QlCentered.spinner()),
              Positioned(
                left: 12,
                right: 12,
                bottom: 10,
                child: PlaybackTimeline(playback: widget.playback),
              ),
            ],
          ),
        );
      },
    );
  }
}

class AudioPreview extends StatelessWidget {
  static const _timelineRoom = 50.0;

  final FileEntry entry;
  final QuickLookPlaybackController playback;
  final GeneratorPageController page;
  final Signal<bool> editorActive;

  const AudioPreview({
    super.key,
    required this.entry,
    required this.playback,
    required this.page,
    required this.editorActive,
  });

  @override
  Widget build(BuildContext context) {
    final def = GeneratorRegistry.instance.forExtension(
      entry.extension,
      GeneratorUse.quickLook,
    );
    final wholeFile = def != null && def.pagingMode == PagingMode.none;

    return Container(
      color: AppColors.bg,
      child: Stack(
        children: [
          Positioned.fill(
            bottom: _timelineRoom,
            child: def == null
                ? const QlCentered(icon: WaydirIconsRegular.musicNote)
                : Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: GeneratorPreview(
                            entry: entry,
                            page: page,
                            editorActive: editorActive,
                            pageBar: false,
                            fit: wholeFile ? BoxFit.fill : BoxFit.contain,
                          ),
                        ),
                        if (wholeFile)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: _Playhead(playback: playback),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 10,
            child: PlaybackTimeline(playback: playback),
          ),
        ],
      ),
    );
  }
}

class _Playhead extends StatelessWidget {
  final QuickLookPlaybackController playback;

  const _Playhead({required this.playback});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SignalBuilder(
        builder: (context) {
          final total = playback.duration.value;
          if (total <= 0) return const SizedBox.shrink();
          final fraction = (playback.position.value / total).clamp(0.0, 1.0);

          return Stack(
            children: [
              Positioned(
                left: fraction * constraints.maxWidth - 1,
                top: 0,
                bottom: 0,
                width: 2,
                child: ColoredBox(color: AppColors.accent),
              ),
            ],
          );
        },
      ),
    );
  }
}

class PlaybackTimeline extends StatefulWidget {
  final QuickLookPlaybackController playback;

  const PlaybackTimeline({super.key, required this.playback});

  @override
  State<PlaybackTimeline> createState() => _PlaybackTimelineState();
}

class _PlaybackTimelineState extends State<PlaybackTimeline> {
  static const _scrubInterval = Duration(milliseconds: 60);

  double? _dragValue;
  DateTime _lastScrub = DateTime.fromMillisecondsSinceEpoch(0);

  void _scrub(double value) {
    setState(() => _dragValue = value);
    final now = DateTime.now();
    if (now.difference(_lastScrub) < _scrubInterval) return;
    _lastScrub = now;
    widget.playback.seekTo(value, settle: false);
  }

  void _commit(double value) {
    widget.playback.seekTo(value);
    setState(() => _dragValue = null);
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final total = widget.playback.duration.value;
        if (total <= 0) return const SizedBox.shrink();
        final shown = (_dragValue ?? widget.playback.position.value).clamp(
          0.0,
          total,
        );
        final label = context.txt.caption.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        );

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: AppColors.bgSurface.withValues(alpha: 0.9),
              border: Border.all(color: AppColors.borderColor),
            ),
            child: Row(
              children: [
                Text(formatPlaybackTime(shown), style: label),
                Expanded(
                  child: SliderTheme(
                    data: SliderThemeData(
                      trackHeight: 3,
                      activeTrackColor: AppColors.accent,
                      inactiveTrackColor: AppColors.bgDivider,
                      thumbColor: AppColors.accent,
                      overlayColor: AppColors.accent.withValues(alpha: 0.15),
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 12,
                      ),
                    ),
                    child: Slider(
                      value: shown,
                      max: total,
                      onChanged: _scrub,
                      onChangeEnd: _commit,
                    ),
                  ),
                ),
                Text(formatPlaybackTime(total), style: label),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Wraps a playable preview (the in-app video, or the generator frames an
/// external audio player plays alongside) so a click toggles pause, and
/// shows a pause badge while paused. Inert while nothing is playing.
class PlaybackSurface extends StatelessWidget {
  final QuickLookPlaybackController playback;
  final Widget child;

  const PlaybackSurface({
    super.key,
    required this.playback,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final state = playback.state.value;
      final active = playback.canToggle;

      return MouseRegion(
        cursor: active ? SystemMouseCursors.click : MouseCursor.defer,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: active ? playback.togglePause : null,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              child,
              if (state == PlaybackState.paused)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.bgSurface.withValues(alpha: 0.8),
                          border: Border.all(color: AppColors.borderColor),
                        ),
                        child: Icon(
                          WaydirIconsRegular.pause,
                          size: 32,
                          color: AppColors.fgMuted,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }
}
