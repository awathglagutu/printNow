import 'package:flutter/material.dart';

import '../models/print_job.dart';
import '../theme.dart';
import '../utils/format.dart';

class SpecChip extends StatelessWidget {
  const SpecChip({
    super.key,
    required this.label,
    required this.foreground,
    required this.background,
    this.icon,
    this.bold = false,
  });

  final String label;
  final Color foreground;
  final Color background;
  final IconData? icon;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(10)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 14, color: foreground), const SizedBox(width: 5)],
          Text(
            label,
            style: TextStyle(
              color: foreground,
              fontSize: 12,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              letterSpacing: bold ? 0.4 : 0,
            ),
          ),
        ],
      ),
    );
  }
}

/// High-contrast print settings so a COLOR job can't be mistaken for B&W.
class SpecChips extends StatelessWidget {
  const SpecChips({super.key, required this.job});
  final PrintJob job;

  @override
  Widget build(BuildContext context) {
    final tones = Tones.of(context);
    final scheme = Theme.of(context).colorScheme;
    final perCopy = job.pagesPerCopyCount;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        job.isColor
            ? SpecChip(label: 'COLOR', icon: Icons.palette, foreground: Colors.white, background: tones.violet, bold: true)
            : SpecChip(label: 'B&W', icon: Icons.contrast, foreground: tones.slate, background: tones.soft(tones.slate), bold: true),
        SpecChip(
          label: '$perCopy pg${perCopy == 1 ? '' : 's'} × ${job.copies} = ${sheetsLabel(job.totalSheets)}',
          icon: Icons.layers_outlined,
          foreground: scheme.onInverseSurface,
          background: scheme.inverseSurface,
          bold: true,
        ),
        job.isDouble
            ? SpecChip(
                label: job.duplex == Duplex.short ? 'DOUBLE · SHORT EDGE' : 'DOUBLE · LONG EDGE',
                icon: Icons.flip,
                foreground: scheme.onPrimary,
                background: scheme.primary,
                bold: true,
              )
            : SpecChip(label: 'Single-sided', foreground: scheme.onSurfaceVariant, background: scheme.surfaceContainerHighest),
        if (job.pagesPerSheet > 1)
          SpecChip(
            label: '${job.pagesPerSheet} PER SHEET',
            icon: job.pagesPerSheet == 4 ? Icons.grid_view : Icons.view_column_outlined,
            foreground: tones.amber,
            background: tones.soft(tones.amber),
            bold: true,
          ),
        SpecChip(label: job.paperSize, foreground: scheme.onSurfaceVariant, background: scheme.surfaceContainerHighest),
        SpecChip(
          label: 'Pages: ${job.pageRange}',
          icon: job.hasCustomRange ? Icons.filter_list : null,
          foreground: job.hasCustomRange ? tones.amber : scheme.onSurfaceVariant,
          background: job.hasCustomRange ? tones.soft(tones.amber) : scheme.surfaceContainerHighest,
        ),
      ],
    );
  }
}

class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.status});
  final JobStatus status;

  @override
  Widget build(BuildContext context) {
    final tones = Tones.of(context);
    final color = tones.status(status);
    return SpecChip(label: status.label, foreground: color, background: tones.soft(color), bold: true);
  }
}

class CodePill extends StatelessWidget {
  const CodePill({super.key, required this.code});
  final String code;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(6)),
      child: Text(
        code,
        style: TextStyle(fontFamily: 'monospace', fontSize: 11, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant),
      ),
    );
  }
}
