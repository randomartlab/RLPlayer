import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/audio_provider.dart';
import '../screens/settings_screen.dart';
import '../services/desktop_navigation.dart';

/// Shortcuts propagate through focused text fields, preserving normal typing.
/// Playback uses Cmd+P rather than Space so buttons and editors keep their keys.
class DesktopShortcuts extends StatefulWidget {
  const DesktopShortcuts({
    super.key,
    required this.child,
    required this.navigatorKey,
  });

  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;

  @override
  State<DesktopShortcuts> createState() => _DesktopShortcutsState();
}

class _DesktopShortcutsState extends State<DesktopShortcuts> {
  @override
  void initState() {
    super.initState();
    if (Platform.isMacOS) HardwareKeyboard.instance.addHandler(_handleKey);
  }

  @override
  void dispose() {
    if (Platform.isMacOS) HardwareKeyboard.instance.removeHandler(_handleKey);
    super.dispose();
  }

  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent || !HardwareKeyboard.instance.isMetaPressed) {
      return false;
    }
    final key = event.logicalKey;
    final tab = [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
    ].indexOf(key);
    if (tab >= 0) {
      widget.navigatorKey.currentState?.popUntil((route) => route.isFirst);
      DesktopNavigation.selectTab(tab);
      return true;
    }
    final audio = context.read<AudioPlayerProvider>();
    if (key == LogicalKeyboardKey.keyP) {
      if (audio.currentTrack != null) {
        unawaited(audio.isPlaying ? audio.pause() : audio.play());
      }
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (audio.currentTrack != null) unawaited(audio.skipToNext());
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (audio.currentTrack != null) unawaited(audio.skipToPrevious());
    } else if (key == LogicalKeyboardKey.bracketLeft) {
      unawaited(
        widget.navigatorKey.currentState?.maybePop() ?? Future.value(false),
      );
    } else if (key == LogicalKeyboardKey.comma) {
      widget.navigatorKey.currentState?.push(
        MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
      );
    } else {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
