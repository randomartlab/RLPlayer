import 'dart:async';

/// Commands remain available when focus is on the global playback bar.
class DesktopNavigation {
  static final _tabs = StreamController<int>.broadcast(sync: true);
  static Stream<int> get tabs => _tabs.stream;
  static void selectTab(int index) => _tabs.add(index);
}
