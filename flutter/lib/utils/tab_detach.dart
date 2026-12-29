import 'dart:async';
import 'dart:math';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:screen_retriever/screen_retriever.dart';

/// How far the cursor has to leave the window before the dragged tab is
/// detached into a window of its own.
const double kDetachMargin = 12.0;

/// How far the tab has to be dragged before it can be detached.
const double kDetachMinDragDistance = 30.0;

/// How often the cursor position is polled while a tab is dragged.
const Duration kDetachPollInterval = Duration(milliseconds: 40);

/// The place a tab was dropped at.
class TabDropPlace {
  /// The offset of the new window relative to the window that hosts the tab,
  /// in logical pixels with the origin at the top left of the screen.
  final Offset delta;

  /// The visible size of the display the tab was dropped on, in logical
  /// pixels. It is null when the display is not known.
  final Size? displaySize;

  /// The scale factor of that display, it is null when the display does not
  /// report one.
  final double? displayScaleFactor;

  const TabDropPlace(
      {required this.delta, this.displaySize, this.displayScaleFactor});
}

/// Called when a tab is detached from its window into a window of its own.
///
/// [key] is the key of the tab. [place] is the place the tab was dropped at,
/// it is null when the tab was detached without a drop position, in that case
/// the new window keeps the default placement.
typedef TabDetachCallback = Future<void> Function(String key, TabDropPlace? place);

/// Whether [cursor] left the window area [windowRect].
///
/// Both are in logical pixels with the origin at the top left of the screen.
/// [margin] shrinks the window area, a positive value makes the tab detach
/// earlier.
bool isCursorOutsideWindow(Offset cursor, Rect windowRect, {double margin = 0}) {
  return cursor.dx < windowRect.left + margin ||
      cursor.dx > windowRect.right - margin ||
      cursor.dy < windowRect.top + margin ||
      cursor.dy > windowRect.bottom - margin;
}

/// Whether the tab that is being dragged has to be detached into a window of
/// its own.
///
/// The cursor has to move away from the place the drag started at and to
/// leave [windowRect]. [margin] is the distance the cursor has to keep from
/// the edge of the window.
bool shouldDetachTab(Offset cursor, Offset cursorStart, Rect windowRect,
    {double minDistance = 30, double margin = 12}) {
  if ((cursor - cursorStart).distance < minDistance) {
    return false;
  }
  return isCursorOutsideWindow(cursor, windowRect, margin: -margin);
}

/// The factor that converts logical pixels into the coordinate space used by
/// `WindowController.setFrame`.
///
/// The frame of a window is measured in physical pixels on Windows, in points
/// on macOS and in logical pixels on Linux.
double get detachFrameScale =>
    isWindows ? screenRetriever.devicePixelRatio : 1.0;

/// The frame of the window that hosts the detached tab.
///
/// [currentFrame] is the frame of the window that hosts the tab, in the
/// coordinate space used by `WindowController.setFrame`. [dropDelta] is the
/// offset of the new window relative to the current one, in logical pixels.
/// [maxSize] limits the size of the new window, it is null when the window
/// may keep the size of the current one.
Rect detachFrame(Rect currentFrame, Offset dropDelta,
    {double scale = 1.0, Size? maxSize}) {
  final topLeft = currentFrame.topLeft + dropDelta * scale;
  var size = currentFrame.size;
  if (maxSize != null) {
    size = Size(min(size.width, maxSize.width), min(size.height, maxSize.height));
  }
  return Rect.fromLTWH(topLeft.dx, topLeft.dy, size.width, size.height);
}

/// The frame of the new window for a tab that was dropped at [place].
///
/// [windowId] is the window that hosts the tab.
Future<Rect?> detachFrameOf(int windowId, TabDropPlace place) async {
  try {
    final currentFrame = await currentWindowFrame(windowId);
    final displaySize = place.displaySize;
    // The size of a display is reported in the logical pixels of that
    // display, the frame of a window is measured in physical pixels on
    // Windows and in points on macOS and Linux.
    final displayScale = isWindows ? (place.displayScaleFactor ?? 1.0) : 1.0;
    return detachFrame(
      currentFrame,
      place.delta,
      scale: detachFrameScale,
      maxSize: displaySize == null
          ? null
          : Size(displaySize.width * displayScale,
              displaySize.height * displayScale),
    );
  } catch (e) {
    debugPrint('Failed to get the frame of window $windowId: $e');
    return null;
  }
}

/// The frame of the window [windowId], in the coordinate space used by
/// `WindowController.setFrame`.
Future<Rect> currentWindowFrame(int windowId) async {
  return await WindowController.fromWindowId(windowId).getFrame();
}

/// The display that contains [cursor], or the one whose visible area is the
/// closest to it when the cursor is not inside any of them, e.g. when it is
/// over the task bar.
Future<Display?> displayAt(Offset cursor) async {
  try {
    final displays = await screenRetriever.getAllDisplays();
    Display? nearest;
    var nearestDistance = double.infinity;
    for (final display in displays) {
      if (display.visiblePosition == null || display.visibleSize == null) {
        continue;
      }
      final area = displayArea(display);
      if (area.contains(cursor)) {
        return display;
      }
      final distance = distanceToRect(cursor, area);
      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearest = display;
      }
    }
    return nearest;
  } catch (e) {
    debugPrint('Failed to get the list of displays: $e');
  }
  return null;
}

/// The visible area of [display], in logical pixels with the origin at the top
/// left of the screen.
Rect displayArea(Display display) {
  final position = display.visiblePosition!;
  final visibleSize = display.visibleSize!;
  return Rect.fromLTWH(
      position.dx, position.dy, visibleSize.width, visibleSize.height);
}

/// The squared distance between [point] and the closest point of [rect].
double distanceToRect(Offset point, Rect rect) {
  final dx = point.dx < rect.left
      ? rect.left - point.dx
      : (point.dx > rect.right ? point.dx - rect.right : 0.0);
  final dy = point.dy < rect.top
      ? rect.top - point.dy
      : (point.dy > rect.bottom ? point.dy - rect.bottom : 0.0);
  return dx * dx + dy * dy;
}

/// The position of the cursor on the screen, in logical pixels.
///
/// The `screen_retriever` plugin is registered in the main window of a multi
/// window app only, the other windows have to ask the main window for it.
Future<Offset?> globalCursorPosition() async {
  try {
    return await screenRetriever.getCursorScreenPoint();
  } on MissingPluginException {
    // The plugin is not registered in this window, ask the main window.
  } catch (e) {
    debugPrint('Failed to read the cursor position: $e');
    return null;
  }
  try {
    final result =
        await DesktopMultiWindow.invokeMethod(kMainWindowId, kWindowEventGetCursorPos);
    if (result is String && result.isNotEmpty) {
      final parts = result.split(',');
      if (parts.length == 2) {
        final x = double.tryParse(parts[0]);
        final y = double.tryParse(parts[1]);
        if (x != null && y != null) {
          return Offset(x, y);
        }
      }
    }
  } catch (e) {
    debugPrint('Failed to ask the main window for the cursor position: $e');
  }
  return null;
}

/// The message that tells the main window to detach a tab into a window of its
/// own.
///
/// [frame] is the place the tab was dropped at, it is absent when the tab was
/// not dropped at a place.
String detachTabMessage(int windowId, String key, Object sessionId,
    String windowType,
    {Rect? frame}) {
  final message = '$windowId,$key,$sessionId,$windowType';
  if (frame == null) {
    return message;
  }
  return '$message,${frame.left},${frame.top},${frame.width},${frame.height}';
}

/// A tab that can be detached into a window of its own.
///
/// The tab bar is a scrollable list, so a pan gesture on a tab loses the
/// gesture arena against the drag of the list and would never start. The raw
/// pointer events are used instead, they are delivered whatever the gesture
/// arena decides.
///
/// A tab that is dragged out of the window stops receiving pointer events as
/// soon as the cursor leaves the window, so the cursor position is polled to
/// find out whether the tab was dragged out and where it was dropped.
class DetachableTab extends StatefulWidget {
  final String tabKey;
  final TabDetachCallback? onDetach;
  final Widget child;

  const DetachableTab(
      {Key? key,
      required this.tabKey,
      required this.onDetach,
      required this.child})
      : super(key: key);

  @override
  State<DetachableTab> createState() => _DetachableTabState();
}

class _DetachableTabState extends State<DetachableTab> {
  final _childKey = GlobalKey();
  Timer? _timer;
  // The cursor position when the drag started.
  Offset? _cursorStart;
  // The position of the pointer when the drag started, relative to the window.
  Offset? _pointerStart;
  // The top left corner of the window on the screen.
  Offset? _windowOrigin;
  Size _viewSize = Size.zero;
  bool _detaching = false;
  // The pointer is released outside of the window from time to time, that
  // release is never delivered, so the polling stops on its own.
  DateTime? _deadline;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointerStart = _globalPointer(event);
    _viewSize = MediaQuery.of(context).size;
    _readStartCursor();
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_timer != null) {
      return;
    }
    // The drag only starts when the pointer has moved, a click on a tab must
    // not detach it.
    final start = _pointerStart;
    final position = _globalPointer(event);
    if (start != null && position != null && (position - start).distance > 4) {
      _startPolling();
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _stopPolling();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _stopPolling();
  }

  void _startPolling() {
    _timer?.cancel();
    _deadline = DateTime.now().add(const Duration(seconds: 60));
    _timer = Timer.periodic(kDetachPollInterval, (_) => _poll());
  }

  void _stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  /// The position of the pointer, relative to the window.
  ///
  /// The position of a pointer event is relative to the widget that receives
  /// it, the window is what the cursor is compared with.
  Offset? _globalPointer(PointerEvent event) {
    final renderBox =
        _childKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) {
      return null;
    }
    return renderBox.localToGlobal(event.localPosition);
  }

  /// The cursor is at an absolute position, the pointer of the drag is
  /// relative to the window, so their difference is the position of the window.
  Future<void> _readStartCursor() async {
    final cursor = await globalCursorPosition();
    if (!mounted || cursor == null) return;
    _cursorStart = cursor;
    final pointer = _pointerStart;
    if (pointer != null) {
      _windowOrigin = cursor - pointer;
    }
  }

  Future<void> _poll() async {
    if (_detaching) {
      _stopPolling();
      return;
    }
    final deadline = _deadline;
    if (deadline != null && DateTime.now().isAfter(deadline)) {
      _stopPolling();
      return;
    }
    final cursorStart = _cursorStart;
    final pointerStart = _pointerStart;
    if (cursorStart == null || pointerStart == null) {
      return;
    }
    // The cursor is at an absolute position, the pointer is relative to the
    // window, so their difference is the position of the window.
    var windowOrigin = _windowOrigin;
    if (windowOrigin == null) {
      windowOrigin = cursorStart - pointerStart;
      _windowOrigin = windowOrigin;
    }
    Offset cursor;
    try {
      final position = await globalCursorPosition();
      if (position == null) {
        _stopPolling();
        return;
      }
      cursor = position;
    } catch (e) {
      debugPrint('Failed to read the cursor position: $e');
      _stopPolling();
      return;
    }
    // A short drag inside the window never detaches the tab.
    final windowRect = Rect.fromLTWH(windowOrigin.dx, windowOrigin.dy,
        _viewSize.width, _viewSize.height);
    if (!shouldDetachTab(cursor, cursorStart, windowRect,
        minDistance: kDetachMinDragDistance, margin: kDetachMargin)) {
      return;
    }
    _detaching = true;
    _stopPolling();
    try {
      await widget.onDetach!(
          widget.tabKey, await _dropPlace(cursor, windowOrigin));
    } catch (e) {
      _detaching = false;
      debugPrint('Failed to detach the tab: $e');
    }
  }

  /// The place the tab was dropped at.
  ///
  /// The new window keeps the place of the tab in the tab bar and follows the
  /// cursor from there.
  Future<TabDropPlace> _dropPlace(Offset cursor, Offset windowOrigin) async {
    final delta = _tabOriginInWindow() + (cursor - (_cursorStart ?? cursor));
    final display = await displayAt(cursor);
    if (display == null) {
      return TabDropPlace(delta: delta);
    }
    final area = displayArea(display);
    // Keep the new window on the display the cursor is on.
    final origin = windowOrigin + delta;
    return TabDropPlace(
      delta: Offset(
        origin.dx.clamp(area.left, area.right - 1) - windowOrigin.dx,
        origin.dy.clamp(area.top, area.bottom - 1) - windowOrigin.dy,
      ),
      displaySize: area.size,
      displayScaleFactor: display.scaleFactor?.toDouble(),
    );
  }

  /// The top left corner of the tab, relative to the window.
  Offset _tabOriginInWindow() {
    final renderBox =
        _childKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) {
      return Offset.zero;
    }
    return renderBox.localToGlobal(Offset.zero);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onDetach == null) {
      return widget.child;
    }
    return Listener(
      // The raw pointer events are used instead of a gesture: the tab bar is a
      // scrollable list and its drag recognizer wins the gesture arena, so a
      // pan on a tab would never start.
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: KeyedSubtree(
        key: _childKey,
        child: GestureDetector(
          // The pan of upstream is kept: the tab bar must neither scroll nor
          // move the window while a tab is dragged.
          onPanStart: (e) {},
          child: widget.child,
        ),
      ),
    );
  }
}
