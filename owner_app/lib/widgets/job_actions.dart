import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../api/print_api.dart';
import '../app_scope.dart';
import '../models/print_job.dart';
import '../theme.dart';
import '../utils/format.dart';
import 'reject_sheet.dart';

/// Approve / reject / retry / delete flows shared by cards and the preview
/// screen. Each returns true when the action succeeded.
class JobActions {
  const JobActions._();

  static void _snack(BuildContext context, String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
      ));
  }

  static Future<bool> approve(BuildContext context, PrintJob job) async {
    final state = AppScope.read(context);
    if (job.totalSheets > state.approvalThreshold) {
      final confirmed = await _confirmLargeJob(context, job);
      if (confirmed != true || !context.mounted) return false;
    }
    HapticFeedback.mediumImpact();
    try {
      await state.approve(job);
      if (!context.mounted) return true;
      final dry = state.isDryRun && state.dryRunReminders ? ' (dry run — simulated)' : '';
      _snack(context, 'Approved — printing ${job.customerName}\'s file$dry');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  static Future<bool?> _confirmLargeJob(BuildContext context, PrintJob job) {
    final tones = Tones.of(context);
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(Icons.warning_amber_rounded, color: tones.amber, size: 32),
        title: Text('Print ${job.totalSheets} sheets?'),
        content: Text(
          '${job.customerName} asked for ${job.pagesPerCopyCount} page(s) × ${job.copies} '
          'in ${job.isColor ? 'COLOR' : 'B&W'} on ${job.paperSize}.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Approve & Print')),
        ],
      ),
    );
  }

  static Future<bool> reject(BuildContext context, PrintJob job) async {
    final reason = await showRejectSheet(context, job);
    if (reason == null || !context.mounted) return false;
    try {
      await AppScope.read(context).reject(job, reason);
      if (context.mounted) _snack(context, 'Request from ${job.customerName} rejected.');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  static Future<bool> retry(BuildContext context, PrintJob job) async {
    try {
      await AppScope.read(context).retry(job);
      if (context.mounted) _snack(context, 'Sent back to the printer.');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  /// Approve every waiting file of a customer request.
  static Future<bool> approveBatch(BuildContext context, PrintBatch batch) async {
    final state = AppScope.read(context);
    final sheets = batch.waitingSheets;
    if (sheets > state.approvalThreshold) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          icon: Icon(Icons.warning_amber_rounded, color: Tones.of(context).amber, size: 32),
          title: Text('Print ${sheetsLabel(sheets)}?'),
          content: Text('${batch.first.customerName} sent ${filesLabel(batch.files.length)}'
              '${batch.anyColor ? ', including COLOR' : ' in B&W'}. Customer pays ${formatRm(batch.totalCents)}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Approve all')),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return false;
    }
    HapticFeedback.mediumImpact();
    try {
      final approved = await state.approveBatch(batch);
      if (context.mounted) {
        final dry = state.isDryRun && state.dryRunReminders ? ' (dry run — simulated)' : '';
        _snack(context, 'Approved ${filesLabel(approved)} for ${batch.first.customerName}$dry');
      }
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  /// Reject every waiting file of a customer request with one reason.
  static Future<bool> rejectBatch(BuildContext context, PrintBatch batch) async {
    final many = batch.files.length > 1;
    final reason = await showRejectSheet(
      context,
      batch.first,
      title: many ? 'Reject all ${batch.files.length} files?' : 'Reject ${batch.first.customerName}\'s request?',
      subtitle: many ? batch.first.customerName : batch.first.originalFilename,
    );
    if (reason == null || !context.mounted) return false;
    try {
      await AppScope.read(context).rejectBatch(batch, reason);
      if (context.mounted) _snack(context, 'Request from ${batch.first.customerName} rejected.');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  /// Final check passed (or a failed job was printed by hand): mark it done so
  /// the customer sees it's ready and on its way.
  static Future<bool> complete(BuildContext context, PrintJob job) async {
    if (job.status == JobStatus.failed) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Printed by hand?'),
          content: Text('Only do this once you have printed and checked ${job.customerName}\'s file yourself. '
              'The customer will see it is ready for delivery.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Mark done')),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return false;
    }
    HapticFeedback.mediumImpact();
    try {
      await AppScope.read(context).complete(job);
      if (context.mounted) _snack(context, '${job.customerName}\'s file is ready for delivery.');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  /// Fetch the customer's file (as a PDF) and open the share sheet, so it can
  /// be saved to Files / Downloads or sent to another device to print by hand.
  static Future<bool> download(BuildContext context, PrintJob job) async {
    final state = AppScope.read(context);
    _snack(context, 'Getting ${job.originalFilename}…');
    try {
      final bytes = await state.fetchPreview(job);
      final stem = job.originalFilename.replaceAll(RegExp(r'\.[A-Za-z0-9]{1,5}$'), '');
      final safe = stem.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_').trim();
      final name = '${safe.isEmpty ? 'document' : safe}.pdf';
      if (!context.mounted) return false;
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(ShareParams(
        files: [XFile.fromData(bytes, mimeType: 'application/pdf', name: name)],
        fileNameOverrides: [name],
        subject: name,
        sharePositionOrigin: box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null,
      ));
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    } catch (e) {
      if (context.mounted) _snack(context, 'Could not save the file: $e', error: true);
      return false;
    }
  }

  static Future<bool> flipReady(BuildContext context, PrintJob job) async {
    HapticFeedback.mediumImpact();
    try {
      await AppScope.read(context).flipReady(job);
      if (context.mounted) _snack(context, 'Printing side 2 for ${job.customerName}…');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  static Future<bool> flipCancel(BuildContext context, PrintJob job) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Skip side 2?'),
        content: Text('${job.customerName}\'s job will finish with only side 1 printed, '
            'and the customer will see that note. The queue then continues.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep waiting')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Skip side 2')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return false;
    try {
      await AppScope.read(context).flipCancel(job);
      if (context.mounted) _snack(context, 'Side 2 skipped.');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  static Future<bool> reprintBacks(BuildContext context, PrintJob job) async {
    try {
      await AppScope.read(context).reprintBacks(job);
      if (context.mounted) _snack(context, 'Reload the printed stack, then tap “Backs ready”.');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }

  static Future<bool> delete(BuildContext context, PrintJob job) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this job?'),
        content: Text('${job.originalFilename} and its staged file will be removed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return false;
    try {
      await AppScope.read(context).delete(job);
      if (context.mounted) _snack(context, 'Job deleted.');
      return true;
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message, error: true);
      return false;
    }
  }
}
