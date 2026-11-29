import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../l10n/l10n.dart';
import '../services/nodakmesh/repeater_claim_flow.dart';
import '../theme/mesh_theme.dart';
import 'mesh_ui.dart';

/// The "Claim on Prizm" sheet: explains why the name changes for a moment,
/// starts only when Claim is tapped, and shows each step as it runs. It
/// can't be swiped away while the name is changed; Cancel still puts the
/// name back first.
Future<ClaimOutcome?> showRepeaterClaimSheet(
  BuildContext context,
  RepeaterClaimFlow flow,
) {
  return showModalBottomSheet<ClaimOutcome>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => RepeaterClaimSheet(flow: flow),
  );
}

class RepeaterClaimSheet extends StatelessWidget {
  final RepeaterClaimFlow flow;

  const RepeaterClaimSheet({super.key, required this.flow});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: flow,
      builder: (context, _) {
        final l10n = context.l10n;
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final started = flow.running || flow.outcome != null;
        final finished = flow.outcome != null && !flow.running;
        final media = MediaQuery.of(context);
        return PopScope(
          canPop: !flow.running,
          // While it runs, back and the header's close button cancel: the
          // name goes back first, then the sheet can close.
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && flow.running) flow.cancel();
          },
          child: Padding(
            padding: EdgeInsets.only(
              bottom: media.viewPadding.bottom + media.viewInsets.bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  BottomSheetHeader(
                    title: l10n.hub_claimOnPrizm,
                    trailing: flow.running
                        ? const Padding(
                            padding: EdgeInsets.only(right: 4),
                            child: SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : null,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text(
                      l10n.claim_explain,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  MeshCard(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      children: [
                        for (final step in ClaimStep.values)
                          _StepRow(flow: flow, step: step),
                      ],
                    ),
                  ),
                  if (finished) _OutcomeCard(flow: flow),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (!started) ...[
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: Text(l10n.common_cancel),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: () => unawaited(flow.run()),
                            child: Text(l10n.claim_start),
                          ),
                        ] else if (flow.running)
                          TextButton(
                            onPressed: flow.cancelRequested
                                ? null
                                : flow.cancel,
                            child: Text(l10n.common_cancel),
                          )
                        else ...[
                          if (flow.restoreFailed) ...[
                            OutlinedButton(
                              onPressed: () => unawaited(flow.retryRestore()),
                              child: Text(l10n.hub_restoreAction),
                            ),
                            const SizedBox(width: 8),
                          ],
                          FilledButton(
                            onPressed: () =>
                                Navigator.pop(context, flow.outcome),
                            child: Text(l10n.common_close),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StepRow extends StatelessWidget {
  final RepeaterClaimFlow flow;
  final ClaimStep step;

  const _StepRow({required this.flow, required this.step});

  static String _title(AppLocalizations l10n, ClaimStep step) => switch (step) {
    ClaimStep.start => l10n.claim_stepStart,
    ClaimStep.readName => l10n.claim_stepReadName,
    ClaimStep.rename => l10n.claim_stepRename,
    ClaimStep.advert => l10n.claim_stepAdvert,
    ClaimStep.wait => l10n.claim_stepWait,
    ClaimStep.restore => l10n.claim_stepRestore,
    ClaimStep.share => l10n.claim_stepShare,
  };

  String? _detail(AppLocalizations l10n) {
    switch (step) {
      case ClaimStep.start:
        return flow.code == null ? null : l10n.claim_code(flow.code!);
      case ClaimStep.readName:
        return flow.originalName;
      case ClaimStep.rename:
        return flow.claimName == null
            ? null
            : l10n.claim_tempName(flow.claimName!);
      case ClaimStep.wait:
        final until = flow.waitUntil;
        if (until == null ||
            flow.state(ClaimStep.wait) != ClaimStepState.running) {
          return null;
        }
        final left = until.difference(DateTime.now());
        final secs = left.isNegative ? 0 : left.inSeconds;
        final time = '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
        return l10n.claim_waitLeft(time);
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = flow.state(step);
    final Widget leading = switch (state) {
      ClaimStepState.running => const SizedBox.square(
        dimension: 24,
        child: Padding(
          padding: EdgeInsets.all(3),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
      ClaimStepState.done => Icon(
        Icons.check_circle,
        color: scheme.primary,
        size: 24,
      ),
      ClaimStepState.failed => Icon(
        Icons.error_outline,
        color: scheme.error,
        size: 24,
      ),
      ClaimStepState.skipped => Icon(
        Icons.remove_circle_outline,
        size: 24,
        color: scheme.outline,
      ),
      ClaimStepState.pending => Icon(
        Icons.radio_button_unchecked,
        size: 24,
        color: scheme.onSurfaceVariant,
      ),
    };
    final detail = _detail(l10n);
    final muted = state == ClaimStepState.skipped;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          leading,
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _title(l10n, step),
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: state == ClaimStepState.running
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: muted ? scheme.onSurfaceVariant : scheme.onSurface,
                  ),
                ),
                if (detail != null)
                  Text(
                    detail,
                    style: step == ClaimStep.start
                        ? MeshTheme.mono(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          )
                        : theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OutcomeCard extends StatelessWidget {
  final RepeaterClaimFlow flow;

  const _OutcomeCard({required this.flow});

  static String _failure(AppLocalizations l10n, ClaimFailure? failure) =>
      switch (failure) {
        ClaimFailure.signedOut => l10n.claim_failSignedOut,
        ClaimFailure.alreadyMaintainer => l10n.claim_failAlreadyMaintainer,
        ClaimFailure.tooManyToday => l10n.claim_failTooManyToday,
        ClaimFailure.notRepeater => l10n.claim_failNotRepeater,
        ClaimFailure.noReply => l10n.claim_failNoReply,
        ClaimFailure.nameRejected => l10n.claim_failNameRejected,
        ClaimFailure.expired => l10n.claim_failExpired,
        ClaimFailure.network || null => l10n.claim_failNetwork,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (icon, color, text) = switch (flow.outcome!) {
      ClaimOutcome.claimed => (
        Icons.verified_outlined,
        scheme.primary,
        l10n.claim_done,
      ),
      ClaimOutcome.timedOut => (
        Icons.schedule,
        scheme.tertiary,
        l10n.claim_timedOut,
      ),
      ClaimOutcome.cancelled => (
        Icons.info_outline,
        scheme.onSurfaceVariant,
        l10n.claim_cancelled,
      ),
      ClaimOutcome.failed => (
        Icons.error_outline,
        scheme.error,
        _failure(l10n, flow.failure),
      ),
    };
    final notes = [
      text,
      if (flow.restoreFailed) l10n.claim_restoreFailed,
      if (flow.outcome == ClaimOutcome.claimed && flow.shareFailed)
        l10n.claim_shareFailed,
    ];
    return MeshCard(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 16),
          Expanded(
            child: Text(notes.join('\n\n'), style: theme.textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}
