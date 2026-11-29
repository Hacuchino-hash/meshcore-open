import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../helpers/snack_bar_builder.dart';
import '../l10n/l10n.dart';

/// Opens [url] in the browser; a snackbar says so when it can't.
Future<void> openExternalLink(BuildContext context, String url) async {
  final opened = await launchUrl(
    Uri.parse(url),
    mode: LaunchMode.externalApplication,
  ).catchError((Object _) => false);
  if (!opened && context.mounted) {
    showDismissibleSnackBar(
      context,
      content: Text(context.l10n.hub_linkFailed),
    );
  }
}
