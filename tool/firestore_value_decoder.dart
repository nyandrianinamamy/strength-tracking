/// Decodes Firestore REST API typed values into plain JSON-compatible values.
Object? decodeFirestoreValue(Map<String, dynamic> value) {
  if (value.containsKey('stringValue')) return value['stringValue'];
  if (value.containsKey('integerValue')) {
    final raw = value['integerValue'];
    return raw is int ? raw : int.parse(raw as String);
  }
  if (value.containsKey('doubleValue')) {
    return (value['doubleValue'] as num).toDouble();
  }
  if (value.containsKey('booleanValue')) return value['booleanValue'];
  if (value.containsKey('nullValue')) return null;
  if (value.containsKey('timestampValue')) return value['timestampValue'];
  if (value.containsKey('arrayValue')) {
    final array = value['arrayValue'] as Map<String, dynamic>;
    final values = (array['values'] as List<dynamic>?) ?? const [];
    return values
        .map((item) => decodeFirestoreValue(item as Map<String, dynamic>))
        .toList();
  }
  if (value.containsKey('mapValue')) {
    final map = value['mapValue'] as Map<String, dynamic>;
    return decodeFirestoreFields(
      (map['fields'] as Map<String, dynamic>?) ?? const {},
    );
  }
  throw FormatException('Unsupported Firestore value: ${value.keys}');
}

Map<String, dynamic> decodeFirestoreFields(Map<String, dynamic> fields) {
  return {
    for (final entry in fields.entries)
      entry.key: decodeFirestoreValue(entry.value as Map<String, dynamic>),
  };
}

/// Decodes the `users/<uid>/data/state` document [fields] into an export,
/// adding [uid] as `legacyFirebaseUid`. Importing the file then keeps the uid,
/// so a device still on the old build recognises the record as migrated.
Map<String, dynamic> decodeUserStateExport(
  Map<String, dynamic> fields, {
  required String uid,
}) {
  return {...decodeFirestoreFields(fields), 'legacyFirebaseUid': uid};
}
