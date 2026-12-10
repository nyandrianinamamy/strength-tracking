import 'package:flutter_test/flutter_test.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';

import '../../tool/firestore_value_decoder.dart';

void main() {
  group('decodeFirestoreValue', () {
    test('decodes scalars', () {
      expect(decodeFirestoreValue({'stringValue': 'a'}), 'a');
      expect(decodeFirestoreValue({'integerValue': '42'}), 42);
      expect(decodeFirestoreValue({'doubleValue': 1.5}), 1.5);
      expect(decodeFirestoreValue({'doubleValue': 2}), 2.0);
      expect(decodeFirestoreValue({'booleanValue': true}), true);
      expect(decodeFirestoreValue({'nullValue': null}), isNull);
    });

    test('decodes timestamp to ISO string', () {
      expect(
        decodeFirestoreValue({'timestampValue': '2026-01-02T03:04:05.123Z'}),
        '2026-01-02T03:04:05.123Z',
      );
    });

    test('decodes arrays including empty', () {
      expect(decodeFirestoreValue({'arrayValue': <String, dynamic>{}}), []);
      expect(
        decodeFirestoreValue({
          'arrayValue': {
            'values': [
              {'integerValue': '1'},
              {'stringValue': 'x'},
            ],
          },
        }),
        [1, 'x'],
      );
    });

    test('decodes nested maps', () {
      expect(
        decodeFirestoreValue({
          'mapValue': {
            'fields': {
              'a': {
                'mapValue': {
                  'fields': {
                    'b': {'integerValue': '7'},
                  },
                },
              },
              'e': {'mapValue': <String, dynamic>{}},
            },
          },
        }),
        {
          'a': {'b': 7},
          'e': <String, dynamic>{},
        },
      );
    });

    test('throws on unknown type', () {
      expect(
        () => decodeFirestoreValue({'weirdValue': 1}),
        throwsFormatException,
      );
    });
  });

  test('decoded document parses with AppState.fromJson', () {
    final fields = {
      'exercises': {'arrayValue': <String, dynamic>{}},
      'routines': {'arrayValue': <String, dynamic>{}},
      'routineGroups': {'arrayValue': <String, dynamic>{}},
      'sessions': {'arrayValue': <String, dynamic>{}},
      'userName': {'stringValue': 'Mamy'},
    };
    final json = decodeFirestoreFields(fields);
    final state = AppState.fromJson(json);
    expect(state.userName, 'Mamy');
    expect(state.exercises, isEmpty);
  });
}
