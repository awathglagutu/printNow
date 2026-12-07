/// Small pure helpers shared by cards and dialogs (unit-tested in test/).
library;

/// "just now", "3m ago", "2h ago", "4d ago".
String timeAgo(DateTime? time, {DateTime? now}) {
  if (time == null) return '';
  final diff = (now ?? DateTime.now()).difference(time);
  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  return '${diff.inDays}d ago';
}

/// Pages printed per copy, honouring a SumatraPDF-style range like "1-3,5".
/// Falls back to [pageCount] when the range is "all" or cannot be parsed.
int pagesPerCopy(int pageCount, String? pageRange) {
  final range = (pageRange ?? 'all').replaceAll(' ', '').toLowerCase();
  if (range.isEmpty || range == 'all') return pageCount;
  final pages = <int>{};
  for (final part in range.split(',')) {
    final bounds = part.split('-');
    final start = int.tryParse(bounds.first);
    final end = bounds.length > 1 ? int.tryParse(bounds[1]) : start;
    if (start == null || end == null || bounds.length > 2) return pageCount;
    for (var page = start; page <= end && page <= pageCount; page++) {
      if (page >= 1) pages.add(page);
    }
  }
  return pages.isEmpty ? pageCount : pages.length;
}

/// 180 -> "RM1.80" (prices are kept in sen).
String formatRm(int cents) => 'RM${(cents / 100).toStringAsFixed(2)}';

/// "1 file", "3 files".
String filesLabel(int count) => '$count file${count == 1 ? '' : 's'}';

/// "1 sheet", "6 sheets".
String sheetsLabel(int count) => '$count sheet${count == 1 ? '' : 's'}';

/// Physical sheets: double-sided prints two pages per sheet, rounded up per copy.
int sheetCount({
  required int pageCount,
  required String pageRange,
  required int copies,
  required bool duplex,
  int pagesPerSheet = 1,
}) {
  final pages = pagesPerCopy(pageCount, pageRange);
  final perSheet = pagesPerSheet < 1 ? 1 : pagesPerSheet;
  final sides = (pages + perSheet - 1) ~/ perSheet;
  final perCopy = duplex ? (sides + 1) ~/ 2 : sides;
  return perCopy * (copies < 1 ? 1 : copies);
}

/// Accepts "abc.trycloudflare.com", "https://x.y/", "https://x.y/admin" and
/// returns a clean origin such as "https://abc.trycloudflare.com".
/// Returns null when the input cannot be a URL.
String? normalizeBaseUrl(String input) {
  var value = input.trim();
  if (value.isEmpty) return null;
  if (!value.contains('://')) value = 'https://$value';
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty || !(uri.scheme == 'https' || uri.scheme == 'http')) {
    return null;
  }
  var path = uri.path;
  for (final suffix in ['/admin/', '/admin', '/']) {
    if (path.endsWith(suffix)) path = path.substring(0, path.length - suffix.length);
  }
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: path)
      .toString();
}
