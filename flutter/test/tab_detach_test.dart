import 'dart:ui';

import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/utils/tab_detach.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a cursor inside the window does not detach the tab', () {
    const window = Rect.fromLTWH(100, 100, 800, 600);
    expect(isCursorOutsideWindow(const Offset(500, 400), window), isFalse);
    expect(isCursorOutsideWindow(const Offset(100, 100), window), isFalse);
    expect(isCursorOutsideWindow(const Offset(900, 700), window), isFalse);
  });

  test('a cursor outside the window detaches the tab', () {
    const window = Rect.fromLTWH(100, 100, 800, 600);
    expect(isCursorOutsideWindow(const Offset(99, 400), window), isTrue);
    expect(isCursorOutsideWindow(const Offset(901, 400), window), isTrue);
    expect(isCursorOutsideWindow(const Offset(500, 99), window), isTrue);
    expect(isCursorOutsideWindow(const Offset(500, 701), window), isTrue);
  });

  test('the margin detaches the tab after the cursor left the window', () {
    const window = Rect.fromLTWH(100, 100, 800, 600);
    expect(
        isCursorOutsideWindow(const Offset(95, 400), window, margin: -12),
        isFalse);
    expect(
        isCursorOutsideWindow(const Offset(87, 400), window, margin: -12),
        isTrue);
  });

  test('the new window keeps the size of the window that hosts the tab', () {
    const current = Rect.fromLTWH(100, 100, 800, 600);
    final frame = detachFrame(current, const Offset(50, -20));
    expect(frame.left, 150);
    expect(frame.top, 80);
    expect(frame.width, 800);
    expect(frame.height, 600);
  });

  test('the frame of a window is measured in physical pixels', () {
    const current = Rect.fromLTWH(100, 100, 1600, 1200);
    final frame = detachFrame(current, const Offset(50, -20), scale: 2.0);
    expect(frame.left, 200);
    expect(frame.top, 60);
    expect(frame.width, 1600);
    expect(frame.height, 1200);
  });

  test('the new window fits the display it was dropped on', () {
    const current = Rect.fromLTWH(100, 100, 3840, 2160);
    final frame = detachFrame(current, Offset.zero,
        scale: 2.0, maxSize: const Size(1920, 1080));
    expect(frame.width, 1920);
    expect(frame.height, 1080);
  });

  test('a window that fits the display keeps its size', () {
    const current = Rect.fromLTWH(100, 100, 1600, 1200);
    final frame = detachFrame(current, Offset.zero,
        scale: 2.0, maxSize: const Size(3840, 2160));
    expect(frame.width, 1600);
    expect(frame.height, 1200);
  });

  test('the frame of a new window is read from the window parameters', () {
    expect(parseParamFrame({}), isNull);
    final frame = parseParamFrame({
      'frame': {'l': 10.0, 't': 20.0, 'w': 300.0, 'h': 400.0}
    });
    expect(frame, const Rect.fromLTWH(10, 20, 300, 400));
  });

  test('a point inside a display is at no distance from it', () {
    const display = Rect.fromLTWH(0, 0, 1920, 1080);
    expect(distanceToRect(const Offset(100, 100), display), 0);
  });

  test('a point outside a display is at the distance of its closest edge', () {
    const display = Rect.fromLTWH(0, 0, 1920, 1080);
    expect(distanceToRect(const Offset(-30, 500), display), 900);
    expect(distanceToRect(const Offset(500, 1100), display), 400);
    expect(distanceToRect(const Offset(2000, 1100), display), 80 * 80 + 20 * 20);
  });

  test('a tab is detached when the cursor leaves the window', () {
    const window = Rect.fromLTWH(100, 100, 800, 600);
    const start = Offset(500, 400);
    expect(
        shouldDetachTab(const Offset(500, 400), start, window), isFalse);
    expect(
        shouldDetachTab(const Offset(520, 400), start, window), isFalse);
    expect(shouldDetachTab(const Offset(1000, 400), start, window), isTrue);
    expect(shouldDetachTab(const Offset(500, 50), start, window), isTrue);
  });

  test('a tab that was moved a little is not detached', () {
    const window = Rect.fromLTWH(100, 100, 800, 600);
    const start = Offset(500, 400);
    // The cursor is outside the window but the drag is too short.
    expect(
        shouldDetachTab(const Offset(890, 400), start, window), isFalse);
    expect(
        shouldDetachTab(const Offset(920, 400), start, window), isTrue);
  });
}
