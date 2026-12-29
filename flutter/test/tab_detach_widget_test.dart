import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/utils/tab_detach.dart';

/// The cursor position the fake `screen_retriever` reports.
///
/// The plugin is not available in a test, so the channel is mocked: the cursor
/// starts inside the window and moves out of it, which is what the drag of a
/// tab looks like.
class _FakeCursor {
  Offset position;
  int calls = 0;

  _FakeCursor(this.position);

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'getCursorScreenPoint':
        calls++;
        return {'x': position.dx, 'y': position.dy};
      case 'getAllDisplays':
        return <Map<String, Object?>>[];
      default:
        return null;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeCursor cursor;

  setUp(() {
    cursor = _FakeCursor(const Offset(100, 100));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('screen_retriever'),
      (call) => cursor.handle(call),
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('screen_retriever'), null);
  });

  /// Builds a tab that is detached when it is dragged out of the window.
  Widget buildTab(
      Future<void> Function(String key, TabDropPlace? place) onDetach) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            height: 100,
            child: DetachableTab(
              tabKey: 'peer',
              onDetach: onDetach,
              child: const SizedBox.expand(child: Text('tab')),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('a tab that is dragged out of the window is detached',
      (tester) async {
    String? detached;
    TabDropPlace? place;
    await tester.pumpWidget(buildTab((key, p) async {
      detached = key;
      place = p;
    }));

    // The drag starts inside the window.
    final gesture = await tester.startGesture(const Offset(300, 300));
    await tester.pump();

    // The cursor leaves the window while the pointer is dragged.
    cursor.position = const Offset(900, 50);
    await gesture.moveBy(const Offset(10, 0));
    await tester.pump();

    // The cursor is polled while the tab is dragged.
    await tester.pump(const Duration(milliseconds: 200));

    expect(detached, 'peer');
    expect(place, isNotNull);
  });

  testWidgets('a tab that is clicked is not detached', (tester) async {
    var detached = false;
    await tester.pumpWidget(buildTab((key, p) async {
      detached = true;
    }));

    final gesture = await tester.startGesture(const Offset(300, 300));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));

    expect(detached, isFalse);
  });

  testWidgets('a tab that is dragged inside the window is not detached',
      (tester) async {
    var detached = false;
    await tester.pumpWidget(buildTab((key, p) async {
      detached = true;
    }));

    final gesture = await tester.startGesture(const Offset(300, 300));
    await tester.pump();
    // The cursor stays inside the window.
    cursor.position = const Offset(220, 60);
    await gesture.moveBy(const Offset(10, 0));
    await tester.pump(const Duration(milliseconds: 200));

    expect(detached, isFalse);
  });

  test('the message that detaches a tab starts with the window id', () {
    // The window id has to be interpolated as a number: '$windowId()' would
    // interpolate the function itself and the main window would not be able to
    // read the window the tab comes from.
    final message =
        detachTabMessage(7, 'peer', 'session', 'RemoteDesktop');
    expect(message, '7,peer,session,RemoteDesktop');
    expect(message.split(',').first, '7');
  });

  test('the message of a tab that was dropped carries the frame', () {
    final message = detachTabMessage(7, 'peer', 'session', 'RemoteDesktop',
        frame: const Rect.fromLTWH(10, 20, 300, 400));
    expect(message, '7,peer,session,RemoteDesktop,10.0,20.0,300.0,400.0');
  });
}
