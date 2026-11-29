import 'package:flutter/widgets.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Dictation into a text field with the device's own speech recogniser (Android, Windows, web).
/// Words appear in the field as they're recognised; tapping the mic again stops.
class Dictation extends ChangeNotifier {
  Dictation._();
  static final Dictation I = Dictation._();

  final _stt = SpeechToText();
  bool? _available; // null until first use: initialising asks for the microphone permission
  bool listening = false;
  double level = 0; // input loudness 0..1, for the mic's pulse
  String? error;

  TextEditingController? _target;
  String _before = '';

  Future<bool> _init() async {
    if (_available != null) return _available!;
    try {
      _available = await _stt.initialize(
        onStatus: (s) {
          if (s == SpeechToText.doneStatus || s == SpeechToText.notListeningStatus) _stopped();
        },
        onError: (e) {
          error = e.errorMsg == 'error_no_match' ? null : e.errorMsg;
          _stopped();
        },
      );
    } catch (e) {
      // No plugin on this platform, or no recogniser installed.
      _available = false;
      error = '$e';
    }
    return _available!;
  }

  /// Starts dictating into [field], after whatever is already typed. Returns an error to show, or null.
  Future<String?> toggle(TextEditingController field) async {
    if (listening) {
      await _stt.stop();
      _stopped();
      return null;
    }
    error = null;
    if (!await _init()) return "Dictation isn't available on this device.";
    _target = field;
    _before = field.text.isEmpty || field.text.endsWith(' ') ? field.text : '${field.text} ';
    listening = true;
    notifyListeners();
    try {
      await _stt.listen(
        onResult: _onResult,
        onSoundLevelChange: (l) {
          level = ((l + 2) / 12).clamp(0.0, 1.0); // dB-ish → 0..1
          notifyListeners();
        },
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          autoPunctuation: true,
          pauseFor: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      _stopped();
      return "Couldn't start dictation: $e";
    }
    return null;
  }

  void _onResult(SpeechRecognitionResult r) {
    final t = _target;
    if (t == null) return;
    final text = _before + r.recognizedWords;
    t.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  void _stopped() {
    if (!listening) return;
    listening = false;
    level = 0;
    _target = null;
    notifyListeners();
  }
}
