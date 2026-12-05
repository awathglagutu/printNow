import '../utils/format.dart';

enum JobStatus {
  pendingApproval('pending_approval', 'Pending'),
  queued('queued', 'Queued'),
  printing('printing', 'Printing'),
  done('done', 'Done'),
  failed('failed', 'Failed'),
  rejected('rejected', 'Rejected'),
  unknown('unknown', 'Unknown');

  const JobStatus(this.wire, this.label);
  final String wire;
  final String label;

  static JobStatus parse(String? value) =>
      JobStatus.values.firstWhere((s) => s.wire == value, orElse: () => JobStatus.unknown);

  bool get isActive =>
      this == JobStatus.pendingApproval || this == JobStatus.queued || this == JobStatus.printing;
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
  final String? trackingCode;
  final String? rejectionReason;
  final String? errorMessage;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isColor => colorMode != 'monochrome';
  bool get hasCustomRange => pageRange.trim().toLowerCase() != 'all' && pageRange.trim().isNotEmpty;
  int get pagesPerCopyCount => pagesPerCopy(pageCount, pageRange);
  int get totalSheets => pagesPerCopyCount * copies;
  String get displayCode => trackingCode ?? '#$id';
  bool get canRetry => fileAvailable && (status == JobStatus.done || status == JobStatus.failed);

  factory PrintJob.fromJson(Map<String, dynamic> json) {
    int asInt(Object? v, int fallback) => v is int ? v : int.tryParse('$v') ?? fallback;
    String asString(Object? v, String fallback) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? fallback : s;
    }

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
      trackingCode: json['tracking_code'] as String?,
      rejectionReason: (json['rejection_reason'] as String?)?.trim(),
      errorMessage: json['error_message'] as String?,
      createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal(),
      updatedAt: DateTime.tryParse('${json['updated_at']}')?.toLocal(),
    );
  }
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
