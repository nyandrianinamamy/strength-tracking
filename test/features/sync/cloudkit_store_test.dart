import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/cloudkit_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dev.mamy_r.kotrana/cloudkit');
  const store = CloudKitStore();
  final calls = <MethodCall>[];

  void mockHandler(Future<Object?>? Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
          calls.add(call);
          return handler(call);
        });
  }

  setUp(calls.clear);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('accountStatus', () {
    for (final status in CloudAccountStatus.values) {
      test('maps "${status.name}"', () async {
        mockHandler((_) async => status.name);

        expect(await store.accountStatus(), status);
        expect(calls.single.method, 'accountStatus');
      });
    }

    test('maps an unknown string to couldNotDetermine', () async {
      mockHandler((_) async => 'somethingNew');

      expect(await store.accountStatus(), CloudAccountStatus.couldNotDetermine);
    });
  });

  group('fetch', () {
    test('returns null when there is no record', () async {
      mockHandler((_) async => null);

      expect(await store.fetch(), isNull);
      expect(calls.single.method, 'fetch');
    });

    test('returns a snapshot from the map', () async {
      mockHandler((_) async => {'json': '{"a":1}', 'changeTag': 'tag-1'});

      final snapshot = await store.fetch();

      expect(snapshot, isNotNull);
      expect(snapshot!.json, '{"a":1}');
      expect(snapshot.changeTag, 'tag-1');
    });
  });

  group('save', () {
    test('passes json and changeTag and returns the new tag', () async {
      mockHandler((_) async => {'changeTag': 'tag-2'});

      final tag = await store.save('{"a":2}', changeTag: 'tag-1');

      expect(tag, 'tag-2');
      expect(calls.single.method, 'save');
      expect(calls.single.arguments, {'json': '{"a":2}', 'changeTag': 'tag-1'});
    });

    test('passes a null changeTag', () async {
      mockHandler((_) async => {'changeTag': 'tag-1'});

      expect(await store.save('{}'), 'tag-1');
      expect(calls.single.arguments, {'json': '{}', 'changeTag': null});
    });

    test('turns a conflict error into CloudConflict', () async {
      mockHandler(
        (_) async => throw PlatformException(
          code: 'conflict',
          details: {'json': '{"server":true}', 'changeTag': 'tag-9'},
        ),
      );

      await expectLater(
        store.save('{}', changeTag: 'tag-1'),
        throwsA(
          isA<CloudConflict>()
              .having((e) => e.server.json, 'server.json', '{"server":true}')
              .having((e) => e.server.changeTag, 'server.changeTag', 'tag-9'),
        ),
      );
    });

    test('rethrows other platform errors', () async {
      mockHandler(
        (_) async => throw PlatformException(
          code: 'cloudkit_error',
          message: 'Network unavailable',
        ),
      );

      await expectLater(
        store.save('{}'),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'cloudkit_error',
          ),
        ),
      );
    });
  });
}
