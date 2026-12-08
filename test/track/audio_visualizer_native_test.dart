// Copyright 2024 LiveKit, Inc.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:async';

import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:mockito/mockito.dart';

import 'package:livekit_client/src/track/audio_visualizer.dart';
import 'package:livekit_client/src/track/audio_visualizer_native.dart';
import 'package:livekit_client/src/track/local/local.dart' show AudioTrack;

class _MockMediaStreamTrack extends Mock implements rtc.MediaStreamTrack {}

class _MockAudioTrack extends Mock implements AudioTrack {
  @override
  rtc.MediaStreamTrack get mediaStreamTrack => mediaTrack;

  final rtc.MediaStreamTrack mediaTrack;

  _MockAudioTrack(this.mediaTrack);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methodChannel = MethodChannel('livekit_client');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final nativeCalls = <MethodCall>[];
  final eventChannels = <String>[];
  late _MockMediaStreamTrack mediaTrack;
  late _MockAudioTrack track;

  setUp(() {
    nativeCalls.clear();
    eventChannels.clear();
    mediaTrack = _MockMediaStreamTrack();
    when(mediaTrack.id).thenReturn('track-1');
    track = _MockAudioTrack(mediaTrack);
    messenger.setMockMethodCallHandler(methodChannel, (call) async {
      nativeCalls.add(call);
      return switch (call.method) {
        'startVisualizer' => true,
        _ => null,
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(methodChannel, null);
  });

  group('AudioVisualizerNative lifecycle', () {
    test('opens the event stream only after native startup succeeds', () async {
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();

      expect(nativeCalls.map((call) => call.method), ['startVisualizer']);
      expect(eventChannels, hasLength(1));
      await visualizer.dispose();
      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
    });

    test('serializes stop behind an in-flight start and uses the captured track ID', () async {
      final started = Completer<bool>();
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        if (call.method == 'startVisualizer') return started.future;
        return null;
      });
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels);

      final start = visualizer.start();
      final stop = visualizer.stop();
      await Future<void>.delayed(Duration.zero);
      expect(nativeCalls.map((call) => call.method), ['startVisualizer']);
      when(mediaTrack.id).thenReturn('track-2');
      started.complete(true);
      await Future.wait([start, stop]);

      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
      expect(nativeCalls.last.arguments['trackId'], 'track-1');
      await visualizer.dispose();
    });

    test('dispose during startup does not subscribe after native startup completes', () async {
      final started = Completer<bool>();
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        if (call.method == 'startVisualizer') return started.future;
        return null;
      });
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels);

      final start = visualizer.start();
      await Future<void>.delayed(Duration.zero);
      final disposing = visualizer.dispose();
      started.complete(true);
      await Future.wait([start, disposing]);

      expect(eventChannels, isEmpty);
      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
    });

    test('failed native stop can be retried on the same visualizer', () async {
      var stopAttempts = 0;
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        if (call.method == 'startVisualizer') return true;
        if (call.method == 'stopVisualizer' && stopAttempts++ == 0) {
          throw PlatformException(code: 'VISUALIZER_ERROR');
        }
        return null;
      });
      final visualizer = AudioVisualizerNative.forTesting(
        track,
        visualizerOptions: const AudioVisualizerOptions(),
        isAndroid: true,
      );
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();
      when(mediaTrack.id).thenReturn('track-2');
      await visualizer.start();
      await visualizer.stop();

      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer', 'stopVisualizer']);
      expect(nativeCalls.where((call) => call.method == 'stopVisualizer').map((call) => call.arguments['trackId']), [
        'track-1',
        'track-1',
      ]);
      await visualizer.dispose();
    });

    test('Android startup failure cleans up without subscribing', () async {
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        return call.method == 'startVisualizer' ? false : null;
      });
      final visualizer = AudioVisualizerNative.forTesting(
        track,
        visualizerOptions: const AudioVisualizerOptions(),
        isAndroid: true,
      );
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();

      expect(eventChannels, isEmpty);
      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
      await visualizer.dispose();
    });

    test('failed Android startup retries partial native cleanup before restarting', () async {
      final visualizer = AudioVisualizerNative.forTesting(
        track,
        visualizerOptions: const AudioVisualizerOptions(),
        isAndroid: true,
      );
      var startAttempts = 0;
      var stopAttempts = 0;
      var nativeVisualizerRunning = false;
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        switch (call.method) {
          case 'startVisualizer':
            if (startAttempts++ == 0) {
              nativeVisualizerRunning = true;
              throw PlatformException(code: 'VISUALIZER_ERROR');
            }
            nativeVisualizerRunning = true;
            return true;
          case 'stopVisualizer':
            if (stopAttempts++ == 0) throw PlatformException(code: 'VISUALIZER_ERROR');
            nativeVisualizerRunning = false;
            return null;
        }
        return null;
      });
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();
      await visualizer.start();
      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
      expect(nativeVisualizerRunning, isTrue);
      expect(eventChannels, isEmpty);

      await visualizer.stop();
      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer', 'stopVisualizer']);
      expect(nativeVisualizerRunning, isFalse);

      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();
      expect(nativeCalls.map((call) => call.method), [
        'startVisualizer',
        'stopVisualizer',
        'stopVisualizer',
        'startVisualizer',
        'stopVisualizer',
      ]);
      expect(eventChannels, hasLength(1));
      expect(nativeVisualizerRunning, isFalse);
      await visualizer.dispose();
    });

    test('non-Android startup failure keeps legacy event subscription behavior', () async {
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        return call.method == 'startVisualizer' ? false : null;
      });
      final visualizer = AudioVisualizerNative.forTesting(
        track,
        visualizerOptions: const AudioVisualizerOptions(),
        isAndroid: false,
      );
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();

      expect(eventChannels, hasLength(1));
      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
      await visualizer.dispose();
    });

    test('non-Android failed stop clears ownership like the PR implementation', () async {
      var stopAttempts = 0;
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        if (call.method == 'stopVisualizer' && stopAttempts++ == 0) {
          throw PlatformException(code: 'VISUALIZER_ERROR');
        }
        return call.method == 'startVisualizer' ? true : null;
      });
      final visualizer = AudioVisualizerNative.forTesting(
        track,
        visualizerOptions: const AudioVisualizerOptions(),
        isAndroid: false,
      );
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();
      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();

      expect(nativeCalls.map((call) => call.method), [
        'startVisualizer',
        'stopVisualizer',
        'startVisualizer',
        'stopVisualizer',
      ]);
      await visualizer.dispose();
    });

    test('dispose cancels a queued event before native stop and emits nothing', () async {
      final stopCalled = Completer<void>();
      final allowStop = Completer<void>();
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        if (call.method == 'stopVisualizer') {
          stopCalled.complete();
          await allowStop.future;
        }
        return call.method == 'startVisualizer' ? true : null;
      });
      MockStreamHandlerEventSink? eventSink;
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels, onListen: (_, sink) => eventSink = sink);
      final receivedEvents = <Object?>[];
      visualizer.events.listen(receivedEvents.add);

      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      eventSink!.success({'level': 1});
      final disposing = visualizer.dispose();
      await stopCalled.future;
      await Future<void>.delayed(Duration.zero);

      expect(receivedEvents, isEmpty);
      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
      allowStop.complete();
      await disposing;
      await Future<void>.delayed(Duration.zero);
      expect(receivedEvents, isEmpty);
    });

    test('stop cancels the subscription before native cleanup', () async {
      final order = <String>[];
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        order.add(call.method);
        return call.method == 'startVisualizer' ? true : null;
      });
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels, order: order);

      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();

      expect(order.indexOf('cancel'), lessThan(order.indexOf('stopVisualizer')));
      await visualizer.dispose();
    });

    test('a successful stop allows a later start and repeated calls are idempotent', () async {
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();
      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();
      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      await visualizer.stop();
      await visualizer.stop();

      expect(nativeCalls.map((call) => call.method), [
        'startVisualizer',
        'stopVisualizer',
        'startVisualizer',
        'stopVisualizer',
      ]);
      expect(eventChannels, hasLength(2));
      await visualizer.dispose();
    });

    test('changed track still stops using the startup track ID', () async {
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();
      await Future<void>.delayed(Duration.zero);
      when(mediaTrack.id).thenReturn('replacement-track');
      await visualizer.stop();

      expect(nativeCalls.last.arguments['trackId'], 'track-1');
      await visualizer.dispose();
    });

    test('dispose waits for an in-flight start and stops the started track', () async {
      final started = Completer<bool>();
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        if (call.method == 'startVisualizer') return started.future;
        return null;
      });
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels);

      final start = visualizer.start();
      await Future<void>.delayed(Duration.zero);
      expect(nativeCalls.map((call) => call.method), ['startVisualizer']);
      final disposing = visualizer.dispose();
      started.complete(true);
      await Future.wait([start, disposing]);

      expect(nativeCalls.map((call) => call.method), ['startVisualizer', 'stopVisualizer']);
      expect(nativeCalls.last.arguments['trackId'], 'track-1');
    });
  });
}

void _registerEventChannel(
  TestDefaultBinaryMessenger messenger,
  AudioVisualizerNative visualizer,
  List<String> events, {
  List<String>? order,
  void Function(Object?, MockStreamHandlerEventSink)? onListen,
}) {
  messenger.setMockStreamHandler(
    EventChannel('io.livekit.audio.visualizer/eventChannel-track-1-${visualizer.visualizerId}'),
    _TestStreamHandler(
      onListenCallback: (arguments, sink) {
        events.add('listen:$arguments');
        order?.add('listen');
        onListen?.call(arguments, sink);
      },
      onCancelCallback: () => order?.add('cancel'),
    ),
  );
}

class _TestStreamHandler extends MockStreamHandler {
  final void Function(Object? arguments, MockStreamHandlerEventSink sink) onListenCallback;
  final void Function() onCancelCallback;

  _TestStreamHandler({required this.onListenCallback, required this.onCancelCallback});

  @override
  void onListen(Object? arguments, MockStreamHandlerEventSink events) {
    onListenCallback(arguments, events);
  }

  @override
  void onCancel(Object? arguments) => onCancelCallback();
}
