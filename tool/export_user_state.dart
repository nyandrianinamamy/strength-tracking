import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'firestore_value_decoder.dart';

const _defaultProjectId = 'myappv4';

Future<void> main(List<String> args) async {
  String? uid;
  String? out;
  var all = false;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--uid':
        uid = i + 1 < args.length ? args[++i] : null;
      case '--out':
        out = i + 1 < args.length ? args[++i] : null;
      case '--all-allowed':
        all = true;
      default:
        _usage();
    }
  }
  if (!all && (uid == null || uid.isEmpty)) _usage();

  final projectId =
      Platform.environment['KOTRANA_FIREBASE_PROJECT']?.trim().isNotEmpty ==
          true
      ? Platform.environment['KOTRANA_FIREBASE_PROJECT']!.trim()
      : _defaultProjectId;
  final accessToken = Platform.environment['KOTRANA_FIREBASE_ACCESS_TOKEN']
      ?.trim();
  if (accessToken == null || accessToken.isEmpty) {
    stderr.writeln(
      'Missing KOTRANA_FIREBASE_ACCESS_TOKEN. Generate one with:\n'
      '  gcloud auth print-access-token\n\n'
      'Then run:\n'
      '  KOTRANA_FIREBASE_ACCESS_TOKEN="\$(gcloud auth print-access-token)" '
      'dart run tool/export_user_state.dart --uid <uid> [--out file.json]',
    );
    exit(64);
  }

  final uids = all
      ? await _listUserIds(projectId: projectId, accessToken: accessToken)
      : [uid!];

  for (final id in uids) {
    final state = await _exportState(
      projectId: projectId,
      accessToken: accessToken,
      uid: id,
    );
    final text = const JsonEncoder.withIndent('  ').convert(state);
    final target = all
        ? (out == null
              ? '$id.json'
              : '${out.replaceAll(RegExp(r'/+$'), '')}/$id.json')
        : out;
    if (target == null) {
      stdout.writeln(text);
    } else {
      final file = File(target);
      await file.parent.create(recursive: true);
      await file.writeAsString(text);
      stdout.writeln('Wrote $target');
    }
  }
}

Future<List<String>> _listUserIds({
  required String projectId,
  required String accessToken,
}) async {
  final ids = <String>[];
  String? pageToken;
  do {
    final data = await _getJson(
      Uri.https(
        'firestore.googleapis.com',
        '/v1/projects/$projectId/databases/(default)/documents/users',
        {'pageSize': '300', 'showMissing': 'true', 'pageToken': ?pageToken},
      ),
      accessToken: accessToken,
    );
    for (final doc in (data['documents'] as List<dynamic>? ?? const [])) {
      final name = (doc as Map<String, dynamic>)['name'] as String;
      ids.add(name.split('/').last);
    }
    pageToken = data['nextPageToken'] as String?;
  } while (pageToken != null && pageToken.isNotEmpty);
  return ids;
}

Future<Map<String, dynamic>> _exportState({
  required String projectId,
  required String accessToken,
  required String uid,
}) async {
  final data = await _getJson(
    Uri.https(
      'firestore.googleapis.com',
      '/v1/projects/$projectId/databases/(default)/documents/users/$uid/data/state',
    ),
    accessToken: accessToken,
  );
  return decodeUserStateExport(
    (data['fields'] as Map<String, dynamic>?) ?? const {},
    uid: uid,
  );
}

Future<Map<String, dynamic>> _getJson(
  Uri uri, {
  required String accessToken,
}) async {
  final response = await http.get(
    uri,
    headers: {
      'authorization': 'Bearer $accessToken',
      'content-type': 'application/json',
    },
  );
  if (response.statusCode != 200) {
    stderr.writeln('GET ${uri.path} failed: HTTP ${response.statusCode}');
    exit(1);
  }
  return jsonDecode(response.body) as Map<String, dynamic>;
}

Never _usage() {
  stderr.writeln(
    'Usage: dart run tool/export_user_state.dart '
    '(--uid <uid> | --all-allowed) [--out file.json|dir]',
  );
  exit(64);
}
