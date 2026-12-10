import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('legal pages live in site/', () {
    expect(File('site/privacy.html').existsSync(), isTrue);
    expect(File('site/terms.html').existsSync(), isTrue);
    expect(File('site/support.html').existsSync(), isTrue);
  });

  test('firebase hosting serves site/ with legal rewrites', () {
    final config =
        jsonDecode(File('firebase.json').readAsStringSync())
            as Map<String, dynamic>;
    final hosting = config['hosting'] as Map<String, dynamic>;

    expect(hosting['public'], 'site');

    final rewrites = (hosting['rewrites'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final bySource = {
      for (final rewrite in rewrites) rewrite['source']: rewrite['destination'],
    };
    expect(bySource['/privacy'], '/privacy.html');
    expect(bySource['/terms'], '/terms.html');
    expect(bySource['/support'], '/support.html');
    expect(bySource.containsKey('**'), isFalse);
  });

  test('privacy page describes local and iCloud storage, not sign-in', () {
    final privacyHtml = File('site/privacy.html').readAsStringSync();

    expect(privacyHtml, contains('<title>Kotrana Privacy Policy</title>'));
    expect(privacyHtml, isNot(contains('Firebase Authentication')));
    expect(privacyHtml.toLowerCase(), isNot(contains('sign in')));
    expect(privacyHtml, contains('iCloud'));
    expect(
      privacyHtml,
      contains('may read sleep, heart rate variability, resting heart rate'),
    );
    expect(
      privacyHtml,
      contains(
        'We do not use HealthKit data for advertising, marketing, or data mining.',
      ),
    );
  });

  test('support page gives App Store users a contact path', () {
    final supportHtml = File('site/support.html').readAsStringSync();

    expect(supportHtml, contains('nyandrianinamamy@gmail.com'));
    expect(supportHtml, contains('href="/privacy"'));
    expect(supportHtml, contains('href="/terms"'));
  });

  test('terms page keeps HealthKit optional', () {
    final termsHtml = File('site/terms.html').readAsStringSync();

    expect(termsHtml, contains('<title>Kotrana Terms of Use</title>'));
    expect(termsHtml, contains('Apple Health integration is optional.'));
  });
}
