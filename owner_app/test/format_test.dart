import 'package:flutter_test/flutter_test.dart';
import 'package:printnow_owner/models/print_job.dart';
import 'package:printnow_owner/utils/format.dart';

void main() {
  group('pagesPerCopy', () {
    test('all pages', () => expect(pagesPerCopy(12, 'all'), 12));
    test('simple range', () => expect(pagesPerCopy(12, '1-3,5'), 4));
    test('overlap counted once', () => expect(pagesPerCopy(12, '1-3,2-4'), 4));
    test('clamped to document', () => expect(pagesPerCopy(3, '2-9'), 2));
    test('garbage falls back', () => expect(pagesPerCopy(7, 'x-y'), 7));
  });

  group('normalizeBaseUrl', () {
    test('adds https', () => expect(normalizeBaseUrl('abc.trycloudflare.com'), 'https://abc.trycloudflare.com'));
    test('strips /admin', () => expect(normalizeBaseUrl('https://abc.trycloudflare.com/admin/'), 'https://abc.trycloudflare.com'));
    test('keeps port', () => expect(normalizeBaseUrl('http://127.0.0.1:8000/'), 'http://127.0.0.1:8000'));
    test('rejects junk', () => expect(normalizeBaseUrl('   '), isNull));
  });

  test('timeAgo', () {
    final now = DateTime(2026, 12, 5, 12);
    expect(timeAgo(now.subtract(const Duration(seconds: 10)), now: now), 'just now');
    expect(timeAgo(now.subtract(const Duration(minutes: 3)), now: now), '3m ago');
    expect(timeAgo(now.subtract(const Duration(hours: 2)), now: now), '2h ago');
  });

  test('PrintJob.fromJson computes sheets', () {
    final job = PrintJob.fromJson({
      'id': 7,
      'status': 'pending_approval',
      'original_filename': 'notes.pdf',
      'page_count': 12,
      'copies': 2,
      'page_range': '1-3',
      'color_mode': 'monochrome',
      'paper_size': 'A4',
      'customer_name': 'Aisyah',
      'customer_note': 'Collecting at 5 PM',
      'tracking_code': 'K7PQ-2XMD',
      'file_available': true,
      'created_at': '2026-12-05T06:41:52+00:00',
    });
    expect(job.status, JobStatus.pendingApproval);
    expect(job.isColor, isFalse);
    expect(job.totalSheets, 6);
    expect(job.hasCustomRange, isTrue);
  });
}
