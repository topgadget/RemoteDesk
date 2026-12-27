import 'dart:math';
import 'dart:ui';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:screen_retriever/screen_retriever.dart';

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
