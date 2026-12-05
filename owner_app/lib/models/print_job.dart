import '../utils/format.dart';

enum JobStatus {
  pendingApproval('pending_approval', 'Pending'),
  queued('queued', 'Queued'),
  printing('printing', 'Printing'),
  awaitingFlip('awaiting_flip', 'Flip needed'),
  backsQueued('backs_queued', 'Side 2 next'),
  printingBack('printing_back', 'Printing side 2'),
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

  bool get isActive => this == pendingApproval || this == queued || this == printing || isHold;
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
  };

  static String valueLabel(String value) => switch (value) {
        'color' => 'Color',
        'monochrome' => 'B&W',
        'simplex' => 'Single',
        'long' => 'Double',
        'short' => 'Double (short edge)',
        _ => value,
      };

  String get label => '${_fieldLabels[field] ?? field}: ${valueLabel(requested)} → ${valueLabel(current)}';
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
    this.duplex = Duplex.simplex,
    this.serverSheets,
    this.adjustments = const [],
    this.ownerMessage = '',
    this.printNote = '',
    this.trackingCode,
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
  final bool fileAvailable;
  final Duplex duplex;
  final int? serverSheets;
  final List<Adjustment> adjustments;
  final String ownerMessage;
  final String printNote;
  final String? trackingCode;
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
      serverSheets ?? sheetCount(pageCount: pageCount, pageRange: pageRange, copies: copies, duplex: isDouble);
  String get displayCode => trackingCode ?? '#$id';
  bool get canRetry => fileAvailable && (status == JobStatus.done || status == JobStatus.failed);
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
      fileAvailable: json['file_available'] == true,
      duplex: Duplex.parse(json['duplex'] as String?),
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
      rejectionReason: (json['rejection_reason'] as String?)?.trim(),
      errorMessage: json['error_message'] as String?,
      createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal(),
      updatedAt: DateTime.tryParse('${json['updated_at']}')?.toLocal(),
    );
  }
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
  const HealthInfo({required this.ok, required this.dryRun, this.version});
  final bool ok;
  final bool dryRun;
  final String? version;

  factory HealthInfo.fromJson(Map<String, dynamic> json) => HealthInfo(
        ok: json['status'] == 'ok',
        dryRun: json['dry_run'] == true,
        version: json['version']?.toString(),
      );
}
