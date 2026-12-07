import '../utils/format.dart';

enum JobStatus {
  pendingApproval('pending_approval', 'Pending'),
  queued('queued', 'Queued'),
  printing('printing', 'Printing'),
  awaitingFlip('awaiting_flip', 'Flip needed'),
  backsQueued('backs_queued', 'Side 2 next'),
  printingBack('printing_back', 'Printing side 2'),

  /// Printed; waits for the owner to check the prints before the customer is
  /// told they're ready for delivery.
  finalCheck('final_check', 'Final check'),
  done('done', 'Done'),
  failed('failed', 'Failed'),
  rejected('rejected', 'Rejected'),
  unknown('unknown', 'Unknown');

  const JobStatus(this.wire, this.label);
  final String wire;
  final String label;

  static JobStatus parse(String? value) =>
      JobStatus.values.firstWhere((s) => s.wire == value, orElse: () => JobStatus.unknown);

  /// Between the two passes of a double-sided job; the printer queue waits.
  bool get isHold => this == awaitingFlip || this == backsQueued || this == printingBack;

  bool get isPrinting => this == printing || this == printingBack;

  bool get isActive => this == pendingApproval || this == queued || this == printing || isHold || this == finalCheck;
}

/// Print sides. `long`/`short` are manual two-pass double-sided jobs.
enum Duplex {
  simplex('simplex', 'Single-sided'),
  long('long', 'Double-sided'),
  short('short', 'Double · short edge');

  const Duplex(this.wire, this.label);
  final String wire;
  final String label;

  static Duplex parse(String? value) => Duplex.values.firstWhere((d) => d.wire == value, orElse: () => Duplex.simplex);

  bool get isDouble => this != Duplex.simplex;
}

/// One setting the owner changed compared with the customer's request.
class Adjustment {
  const Adjustment(this.field, this.requested, this.current);
  final String field;
  final String requested;
  final String current;

  static const _fieldLabels = {
    'copies': 'Copies',
    'page_range': 'Pages',
    'color_mode': 'Color',
    'paper_size': 'Paper',
    'duplex': 'Sides',
    'pages_per_sheet': 'Per sheet',
  };

  static String valueLabel(String value, [String? field]) => field == 'pages_per_sheet'
      ? value
      : switch (value) {
        'color' => 'Color',
        'monochrome' => 'B&W',
        'simplex' => 'Single',
        'long' => 'Double',
        'short' => 'Double (short edge)',
        _ => value,
      };

  String get label =>
      '${_fieldLabels[field] ?? field}: ${valueLabel(requested, field)} → ${valueLabel(current, field)}';
}

class PrintJob {
  const PrintJob({
    required this.id,
    required this.status,
    required this.originalFilename,
    required this.pageCount,
    required this.copies,
    required this.pageRange,
    required this.colorMode,
    required this.paperSize,
    required this.printerName,
    required this.customerName,
    required this.customerNote,
    required this.fileAvailable,
    this.customerRoom = '',
    this.duplex = Duplex.simplex,
    this.pagesPerSheet = 1,
    this.serverSheets,
    this.adjustments = const [],
    this.ownerMessage = '',
    this.printNote = '',
    this.trackingCode,
    this.batchCode,
    this.batchIndex = 1,
    this.batchSize = 1,
    this.priceCents = 0,
    this.rejectionReason,
    this.errorMessage,
    this.createdAt,
    this.updatedAt,
  });

  final int id;
  final JobStatus status;
  final String originalFilename;
  final int pageCount;
  final int copies;
  final String pageRange;
  final String colorMode;
  final String paperSize;
  final String printerName;
  final String customerName;
  final String customerNote;

  /// Where to deliver, e.g. "Block A 101" (empty for older requests).
  final String customerRoom;
  final bool fileAvailable;
  final Duplex duplex;

  /// 1, 2 or 4 document pages printed on each side of the paper.
  final int pagesPerSheet;
  final int? serverSheets;
  final List<Adjustment> adjustments;
  final String ownerMessage;
  final String printNote;
  final String? trackingCode;

  /// The customer's tracking code; shared by every file sent together (max 5).
  final String? batchCode;
  final int batchIndex;
  final int batchSize;

  /// What this file costs the customer, in sen (RM0.01).
  final int priceCents;
  final String? rejectionReason;
  final String? errorMessage;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isColor => colorMode != 'monochrome';
  bool get isDouble => duplex.isDouble;
  bool get hasCustomRange => pageRange.trim().toLowerCase() != 'all' && pageRange.trim().isNotEmpty;
  int get pagesPerCopyCount => pagesPerCopy(pageCount, pageRange);

  /// Physical sheets of paper (double-sided halves it, rounded up per copy).
  int get totalSheets =>
      serverSheets ??
      sheetCount(
        pageCount: pageCount,
        pageRange: pageRange,
        copies: copies,
        duplex: isDouble,
        pagesPerSheet: pagesPerSheet,
      );
  String get requestCode => batchCode ?? trackingCode ?? '#$id';
  String get displayCode => batchSize > 1 ? '$requestCode · $batchIndex/$batchSize' : requestCode;
  bool get canRetry =>
      fileAvailable && (status == JobStatus.finalCheck || status == JobStatus.done || status == JobStatus.failed);

  /// Final check done, or a failed job the owner printed by hand.
  bool get canComplete => status == JobStatus.finalCheck || status == JobStatus.failed;
  bool get canDownload => fileAvailable && status != JobStatus.rejected;
  bool get canReprintBacks => isDouble && canRetry;

  factory PrintJob.fromJson(Map<String, dynamic> json) {
    int asInt(Object? v, int fallback) => v is int ? v : int.tryParse('$v') ?? fallback;
    String asString(Object? v, String fallback) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? fallback : s;
    }

    final rawAdjustments = json['adjustments'];
    return PrintJob(
      id: asInt(json['id'], 0),
      status: JobStatus.parse(json['status'] as String?),
      originalFilename: asString(json['original_filename'], 'Untitled document'),
      pageCount: asInt(json['page_count'], 0),
      copies: asInt(json['copies'], 1),
      pageRange: asString(json['page_range'], 'all'),
      colorMode: asString(json['color_mode'], 'color'),
      paperSize: asString(json['paper_size'], 'A4'),
      printerName: asString(json['printer_name'], 'default'),
      customerName: asString(json['customer_name'], 'Guest'),
      customerNote: (json['customer_note'] as String?)?.trim() ?? '',
      customerRoom: (json['customer_room'] as String?)?.trim() ?? '',
      fileAvailable: json['file_available'] == true,
      duplex: Duplex.parse(json['duplex'] as String?),
      pagesPerSheet: const {1, 2, 4}.contains(json['pages_per_sheet']) ? json['pages_per_sheet'] as int : 1,
      serverSheets: json['sheets'] is int ? json['sheets'] as int : null,
      adjustments: rawAdjustments is List
          ? [
              for (final item in rawAdjustments.whereType<Map>())
                Adjustment('${item['field']}', '${item['requested']}', '${item['current']}'),
            ]
          : const [],
      ownerMessage: (json['owner_message'] as String?)?.trim() ?? '',
      printNote: (json['print_note'] as String?)?.trim() ?? '',
      trackingCode: json['tracking_code'] as String?,
      batchCode: json['batch_code'] as String?,
      batchIndex: asInt(json['batch_index'], 1),
      batchSize: asInt(json['batch_size'], 1),
      priceCents: asInt(json['price_cents'], 0),
      rejectionReason: (json['rejection_reason'] as String?)?.trim(),
      errorMessage: json['error_message'] as String?,
      createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal(),
      updatedAt: DateTime.tryParse('${json['updated_at']}')?.toLocal(),
    );
  }
}

/// One customer request: the files still waiting for approval, plus every
/// file the customer will pay for (rejected files excluded).
class PrintBatch {
  const PrintBatch({required this.code, required this.files, required this.charged});

  final String code;
  final List<PrintJob> files;
  final List<PrintJob> charged;

  PrintJob get first => files.first;
  int get fileCount => first.batchSize > files.length ? first.batchSize : files.length;
  int get totalSheets => charged.fold(0, (sum, j) => sum + j.totalSheets);
  int get totalCents => charged.fold(0, (sum, j) => sum + j.priceCents);
  int get waitingSheets => files.fold(0, (sum, j) => sum + j.totalSheets);
  bool get anyColor => files.any((j) => j.isColor);
}

/// One page of finished jobs from GET /api/history.
class HistoryPage {
  const HistoryPage({required this.jobs, required this.total, required this.page, required this.pages});
  final List<PrintJob> jobs;
  final int total;
  final int page;
  final int pages;

  static const empty = HistoryPage(jobs: [], total: 0, page: 1, pages: 1);
}

/// Shop-wide double-sided settings (returned with every job list).
class DuplexSettings {
  const DuplexSettings({
    this.enabled = true,
    this.reverseBacks = false,
    this.rotateBacks = false,
    this.reloadHint = '',
    this.calibratedAt,
  });

  final bool enabled;
  final bool reverseBacks;
  final bool rotateBacks;
  final String reloadHint;
  final DateTime? calibratedAt;

  bool get isCalibrated => calibratedAt != null;

  factory DuplexSettings.fromJson(Map<String, dynamic> json) => DuplexSettings(
        enabled: json['duplex_enabled'] != false,
        reverseBacks: json['reverse_backs'] == true,
        rotateBacks: json['rotate_backs'] == true,
        reloadHint: (json['reload_hint'] as String?)?.trim() ?? '',
        calibratedAt: json['calibrated_at'] == null ? null : DateTime.tryParse('${json['calibrated_at']}')?.toLocal(),
      );
}

class HealthInfo {
  const HealthInfo({required this.ok, required this.dryRun, this.version, this.apiVersion = 0});
  final bool ok;
  final bool dryRun;
  final String? version;

  /// Server API level; 0 for servers from before it was reported.
  final int apiVersion;

  factory HealthInfo.fromJson(Map<String, dynamic> json) => HealthInfo(
        ok: json['status'] == 'ok',
        dryRun: json['dry_run'] == true,
        version: json['version']?.toString(),
        apiVersion: json['api_version'] is int ? json['api_version'] as int : 0,
      );
}
