import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/controllers/voice_composer_controller.dart';
import 'package:hermes_android/core/services/android_voice_composer_adapter.dart';
import 'package:hermes_android/core/services/hands_free_voice_platform.dart';
import 'package:hermes_android/core/services/voice_composer_adapter.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'support/fake_hands_free_voice.dart';

void main() {
  testWidgets(
    'HF03 Android manual range replacement and Stop final remain draft-only',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'prefix suffix',
          selection: TextSelection(baseOffset: 7, extentOffset: 13),
        ),
      );
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      expect(await composer.start(localeId: 'en_AU'), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'partial', 'isFinal': false});
      expect(text.text, 'prefix partial');
      final stopGate = native.holds['finishRecognition'] = Completer();
      final stop = composer.stop();
      await tester.pump();
      native.emit('speechResult', {
        'transcript': 'genuine final',
        'isFinal': true,
      });
      native.emit('recognitionEnded', {
        'reason': 'final',
        'hadNativeFinal': true,
      });
      stopGate.complete();
      await stop;
      expect(text.text, 'prefix genuine final');
      expect(composer.listening, isFalse);
      expect(
        native.calls
            .where((call) => call.method == 'recognizeOnce')
            .single
            .args,
        allOf(
          containsPair('purpose', 'manual'),
          containsPair('pauseForMs', 8000),
          containsPair('listenForMs', 60000),
          containsPair('noSpeechTimeoutMs', null),
        ),
      );
      expect(composer.paused, isFalse);
      expect(native.count('armWake'), 0);
      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );
  testWidgets(
    'HF03 Cancel exact snapshot rejects native late results and joins held start',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      const snapshot = TextEditingValue(
        text: 'keep exact',
        selection: TextSelection(baseOffset: 1, extentOffset: 4),
      );
      final text = TextEditingController.fromValue(snapshot);
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      final startedGate = native.holds['recognizeOnce'] = Completer();
      final start = composer.start();
      await tester.pump();
      final cancel = composer.cancel();
      native.emit('speechResult', {'transcript': 'late', 'isFinal': true});
      startedGate.complete();
      await start;
      await cancel;
      await adapter.settle();
      expect(text.value, snapshot);
      expect(native.audio, 'none');
      expect(native.count('stop'), 1);
      expect(composer.listening, isFalse);
      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );
  testWidgets(
    'HF03 pending permission canceled before grant cannot start Android recognition',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform()..permission = false;
      final permission = native.holds['permission'] = Completer();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController(text: 'manual');
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      final start = composer.start();
      await tester.pump();
      final cancel = composer.cancel();
      permission.complete();
      expect(await start, isFalse);
      await cancel;
      expect(native.count('recognizeOnce'), 0);
      expect(text.text, 'manual');
      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );
  testWidgets(
    'HF03 failed native release prevents another manual acquisition',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      await adapter.initialize(onStatus: (_) {}, onError: (_) {});
      await adapter.listen(
        onResult: ({required transcript, required isFinal}) {},
      );
      final barrier = native.holds['stop'] = Completer();
      final canceled = adapter.cancel();
      barrier.completeError(StateError('stop unconfirmed'));
      await expectLater(canceled, throwsStateError);
      await expectLater(
        adapter.listen(onResult: ({required transcript, required isFinal}) {}),
        throwsStateError,
      );
      // Release the fixture for teardown; production remains admission-fenced.
      native.holds.remove('stop');
      adapter.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );

  testWidgets(
    'Android adapter natural end pauses after speech, rejects stale gen, and continues cleanly',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'Draft:',
          selection: TextSelection.collapsed(offset: 6),
        ),
      );
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );

      expect(await composer.start(localeId: 'en_AU'), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'first', 'isFinal': false});
      expect(text.text, 'Draft: first');
      native.finalAndEnd('first part.');
      await tester.pump();
      await composer.settle();

      expect(text.text, 'Draft: first part.');
      expect(composer.listening, isFalse);
      expect(composer.paused, isTrue);
      expect(native.count('recognizeOnce'), 1); // Never auto-restarts.

      // Stale event from generation 1 is ignored.
      native.stream.add(
        VoicePlatformEvent.parse({
          'protocolVersion': 1,
          'ownerId': 'manual',
          'generation': 1,
          'seq': 99,
          'operationId': 'manual-1',
          'type': 'speechResult',
          'transcript': 'stale gen 1',
          'isFinal': true,
        }),
      );
      await tester.pump();
      expect(text.text, 'Draft: first part.');

      // Explicit continue acquires generation 2 with 8s pause window.
      expect(await composer.start(localeId: 'en_AU'), isTrue);
      expect(composer.paused, isFalse);
      native.ready();
      native.finalAndEnd('second part.');
      await tester.pump();
      await composer.settle();

      expect(text.text, 'Draft: first part. second part.');
      expect(composer.paused, isTrue);
      expect(native.count('recognizeOnce'), 2);
      final calls = native.calls
          .where((c) => c.method == 'recognizeOnce')
          .toList();
      expect(calls[0].args['generation'], 1);
      expect(calls[0].args['pauseForMs'], 8000);
      expect(calls[1].args['generation'], 2);
      expect(calls[1].args['pauseForMs'], 8000);

      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );

  testWidgets(
    'Android adapter no-speech, empty, error, deadline, and native stopped never enter paused',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController(text: 'Keep');
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );

      // 1. noSpeech without prior speech
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('recognitionEnded', {
        'reason': 'noSpeech',
        'hadNativeFinal': false,
      });
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);
      expect(composer.status, isNull);
      expect(text.text, 'Keep');

      // 2. empty native final without prior speech
      expect(await composer.start(), isTrue);
      native.ready();
      native.finalAndEnd('');
      await tester.pump();
      await composer.settle();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);
      expect(composer.status, isNull);
      expect(text.text, 'Keep');

      // 3. deadline after partial speech is an error, not a paused continuation
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'partial', 'isFinal': false});
      native.emit('recognitionEnded', {
        'reason': 'deadline',
        'hadNativeFinal': false,
      });
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);
      expect(composer.status, 'Speech recognition is unavailable');

      // 4. native stopped (e.g. background revocation) after partial is not paused
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'more', 'isFinal': false});
      native.emit('stopped', {'reason': 'background'});
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);

      // 5. partial + natural empty end retains draft and enters paused
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'spoken', 'isFinal': false});
      native.emit('recognitionEnded', {
        'reason': 'empty',
        'hadNativeFinal': false,
      });
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isTrue);

      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );

  testWidgets(
    'SpeechToTextVoiceComposerAdapter passes 8s pauseFor and supports natural pause + continue',
    (tester) async {
      final stt = _FakeSpeechToText();
      final adapter = SpeechToTextVoiceComposerAdapter(speechToText: stt);
      final text = TextEditingController(text: 'Hello');
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      addTearDown(() {
        composer.dispose();
        text.dispose();
      });

      expect(await composer.start(localeId: 'en_AU'), isTrue);
      expect(stt.lastOptions, isNotNull);
      expect(stt.lastOptions!.pauseFor, const Duration(seconds: 8));
      expect(stt.lastOptions!.listenFor, const Duration(seconds: 60));
      expect(stt.lastOptions!.listenMode, ListenMode.dictation);
      expect(stt.lastOptions!.partialResults, isTrue);
      expect(stt.lastOptions!.localeId, 'en_AU');

      stt.emitResult('world', isFinal: true);
      await tester.pump();
      await composer.settle();
      expect(text.text, 'Hello world');
      expect(composer.listening, isFalse);
      expect(composer.paused, isTrue);
      expect(stt.listenCount, 1);

      expect(await composer.start(localeId: 'en_AU'), isTrue);
      expect(stt.listenCount, 2);
      stt.emitResult('again', isFinal: true);
      await tester.pump();
      await composer.settle();
      expect(text.text, 'Hello world again');
      expect(composer.paused, isTrue);
    },
  );
}

class _FakeSpeechToText implements SpeechToText {
  SpeechListenOptions? lastOptions;
  SpeechStatusListener? _onStatus;
  SpeechResultListener? _onResult;
  int listenCount = 0;
  int stopCount = 0;
  int cancelCount = 0;

  @override
  Future<bool> get hasPermission async => true;

  @override
  Future<bool> initialize({
    SpeechErrorListener? onError,
    SpeechStatusListener? onStatus,
    debugLogging = false,
    Duration finalTimeout = SpeechToText.defaultFinalTimeout,
    List<SpeechConfigOption>? options,
  }) async {
    _onStatus = onStatus;
    return true;
  }

  @override
  Future<dynamic> listen({
    SpeechResultListener? onResult,
    Duration? listenFor,
    Duration? pauseFor,
    String? localeId,
    SpeechSoundLevelChange? onSoundLevelChange,
    dynamic cancelOnError = false,
    dynamic partialResults = true,
    dynamic onDevice = false,
    ListenMode listenMode = ListenMode.confirmation,
    dynamic sampleRate = 0,
    SpeechListenOptions? listenOptions,
  }) async {
    listenCount += 1;
    lastOptions = listenOptions;
    _onResult = onResult;
    _onStatus?.call('listening');
  }

  @override
  Future<void> stop() async {
    stopCount += 1;
    _onStatus?.call('done');
  }

  @override
  Future<void> cancel() async {
    cancelCount += 1;
    _onStatus?.call('notListening');
  }

  void emitResult(String words, {required bool isFinal}) {
    _onResult?.call(
      SpeechRecognitionResult(
        [SpeechRecognitionWords(words, null, 1.0)],
        isFinal ? ResultType.finalResult.value : ResultType.partial.value,
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
