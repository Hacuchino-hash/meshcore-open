import 'package:flutter/material.dart';

import '../screens/channels_screen.dart';
import '../screens/contacts_screen.dart';
import '../screens/map_screen.dart';
import '../screens/nodakmesh_hub_screen.dart';

/// Shows the main screens as the only route once a radio has connected.
void navigateToMainAfterConnect(BuildContext context) {
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const ChannelsScreen()),
    (_) => false,
  );
}

/// The main screens in [QuickSwitchBar] order. A new tab adds its
/// destination there and its page here.
Widget quickSwitchPage(int index) => switch (index) {
  0 => const ContactsScreen(hideBackButton: true),
  1 => const ChannelsScreen(hideBackButton: true),
  2 => const MapScreen(hideBackButton: true),
  _ => const NodakMeshHubScreen(),
};
