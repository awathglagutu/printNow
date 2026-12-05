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

  group('sheetCount', () {
    test('single-sided', () => expect(sheetCount(pageCount: 5, pageRange: 'all', copies: 2, duplex: false), 10));
    test('double-sided pads odd pages per copy', () => expect(sheetCount(pageCount: 5, pageRange: 'all', copies: 2, duplex: true), 6));
    test('double-sided with range', () => expect(sheetCount(pageCount: 12, pageRange: '1-4', copies: 1, duplex: true), 2));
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
    expect(job.isDouble, isFalse);
  });

  test('PrintJob.fromJson reads double-sided fields', () {
    final job = PrintJob.fromJson({
      'id': 8,
      'status': 'awaiting_flip',
      'page_count': 5,
      'copies': 2,
      'duplex': 'long',
      'sheets': 6,
      'adjustments': [
        {'field': 'color_mode', 'requested': 'color', 'current': 'monochrome'},
      ],
      'owner_message': 'Ink is out',
    });
    expect(job.status, JobStatus.awaitingFlip);
    expect(job.status.isHold, isTrue);
    expect(job.isDouble, isTrue);
    expect(job.totalSheets, 6);
    expect(job.adjustments.single.label, 'Color: Color → B&W');
  });
}
