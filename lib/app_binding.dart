import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The app's binding: the stock one, plus one repair before every touch.
///
/// From Casebook and Journal. On Android an on-screen keyboard can send a real Shift key
/// event when its Shift key is tapped. This Flutter version (3.27) is then
/// left believing a Shift key is held down, because the matching key-up
/// never comes (flutter/flutter#184744). From then on every tap in a text
/// box is read as a Shift-click: it selects from the cursor to the finger
/// instead of moving the cursor, and a first tap into a box that never had
/// a cursor leaves it at the very end of the text.
///
/// A finger or a pen on the glass is never a Shift-click, so any Shift the
/// keyboard state still holds is let go just before the touch is handled.
/// A mouse keeps its Shift-click, and nothing changes on Windows.
class ChatBinding extends WidgetsFlutterBinding {
  static ChatBinding? _made;

  /// Use in place of WidgetsFlutterBinding.ensureInitialized().
  static WidgetsBinding ensureInitialized() {
    _made ??= ChatBinding();
    return WidgetsBinding.instance;
  }

  @override
  void handlePointerEvent(PointerEvent event) {
    if (event is PointerDownEvent) releaseTouchShift(event.kind);
    super.handlePointerEvent(event);
  }
}

/// True when a pointer of this kind can never be a Shift-click: a finger or
/// a pen on Android. (null counts as touch, as Flutter itself treats it.)
bool touchNeverShiftClicks(PointerDeviceKind? kind) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  return kind != PointerDeviceKind.mouse && kind != PointerDeviceKind.trackpad;
}

/// Lets go of every Shift key the keyboard state holds, when [kind] is a
/// touch on Android. Returns whether one was held.
bool releaseTouchShift(PointerDeviceKind? kind) {
  if (!touchNeverShiftClicks(kind)) return false;
  final kb = HardwareKeyboard.instance;
  var released = false;
  for (final key in kb.physicalKeysPressed) {
    final logical = kb.lookUpLayout(key);
    if (logical == null) continue;
    if (logical != LogicalKeyboardKey.shiftLeft && logical != LogicalKeyboardKey.shiftRight) continue;
    try {
      kb.handleKeyEvent(KeyUpEvent(
        physicalKey: key,
        logicalKey: logical,
        timeStamp: Duration(microseconds: DateTime.now().microsecondsSinceEpoch),
        synthesized: true,
      ));
      released = true;
    } catch (_) {
      // Never let the repair break the touch itself.
    }
  }
  return released;
}
