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
import 'dart:io';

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

    test('does not open the event stream when native startup fails', () async {
      if (!Platform.isAndroid) return;
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        nativeCalls.add(call);
        return call.method == 'startVisualizer' ? false : null;
      });
      final visualizer = AudioVisualizerNative(track, visualizerOptions: const AudioVisualizerOptions());
      _registerEventChannel(messenger, visualizer, eventChannels);

      await visualizer.start();

      expect(eventChannels, isEmpty);
      await visualizer.dispose();
      expect(nativeCalls.map((call) => call.method), ['startVisualizer']);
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
  List<String> events,
) {
  messenger.setMockStreamHandler(
    EventChannel('io.livekit.audio.visualizer/eventChannel-track-1-${visualizer.visualizerId}'),
    _TestStreamHandler(onListenCallback: (arguments) => events.add('listen:$arguments')),
  );
}

class _TestStreamHandler extends MockStreamHandler {
  final void Function(Object? arguments) onListenCallback;

  _TestStreamHandler({required this.onListenCallback});

  @override
  void onListen(Object? arguments, MockStreamHandlerEventSink events) {
    onListenCallback(arguments);
  }

  @override
  void onCancel(Object? arguments) {}
}
