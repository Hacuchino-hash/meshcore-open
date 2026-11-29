import '../../l10n/app_localizations.dart';

/// NodakMesh never calls a node down before this much silence: repeaters
/// often go quiet for a day or two (no traffic, an observer offline), and a
/// false "down" costs trust. Prizm's own Discord alerts use the same rule.
const Duration prizmDownAfter = Duration(hours: 72);

/// True only when Prizm heard the node, and not for at least 72 hours.
bool prizmCallsDown(DateTime? lastHeard, DateTime now) =>
    lastHeard != null && now.difference(lastHeard) >= prizmDownAfter;

/// "5m ago", "3h ago", "4d ago".
String prizmAgo(AppLocalizations l10n, DateTime then, DateTime now) {
  final d = now.difference(then);
  if (d.inMinutes < 1) return l10n.time_justNow;
  if (d.inHours < 1) return l10n.time_minutesAgo(d.inMinutes);
  if (d.inDays < 1) return l10n.time_hoursAgo(d.inHours);
  return l10n.time_daysAgo(d.inDays);
}

/// The label for a node's last-heard time: "Last heard 3h ago" under 72
/// hours, "Down: last heard 4d ago" from then on, and "Not heard by Prizm
/// yet" without a time.
String prizmHeardLabel(
  AppLocalizations l10n,
  DateTime? lastHeard,
  DateTime now,
) {
  if (lastHeard == null) return l10n.hub_notHeardYet;
  final ago = prizmAgo(l10n, lastHeard, now);
  return prizmCallsDown(lastHeard, now)
      ? l10n.hub_downLastHeard(ago)
      : l10n.hub_lastHeard(ago);
}
