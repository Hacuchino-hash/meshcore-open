import '../../models/channel.dart';
import '../../models/radio_settings.dart';

/// NodakMesh's channel, a hashtag channel (key from its name).
const String nodakMeshChannelName = '#nodakmesh';

/// The radio settings NodakMesh uses: MeshCore's USA/Canada preset,
/// 910.525 MHz, 62.5 kHz, SF7, CR 4/5.
const String nodakMeshPresetName = 'USA/Canada';

RadioSettings get nodakMeshPreset =>
    RadioSettings.presets.firstWhere((p) => p.$1 == nodakMeshPresetName).$2;

enum SetupState { done, todo, unknown }

/// One radio's NodakMesh checklist, read from its live state.
class NodakMeshSetupStatus {
  final SetupState preset;
  final SetupState channel;
  final SetupState advert;
  final SetupState observer;

  const NodakMeshSetupStatus({
    required this.preset,
    required this.channel,
    required this.advert,
    required this.observer,
  });

  /// The radio itself is wrong for NodakMesh (what the first-connect card
  /// offers to fix). Unknown is not wrong.
  bool get radioNeedsSetup =>
      preset == SetupState.todo || channel == SetupState.todo;

  bool get allDone =>
      preset == SetupState.done &&
      channel == SetupState.done &&
      advert == SetupState.done &&
      observer == SetupState.done;
}

/// Whether the radio uses the NodakMesh preset. Frequency and bandwidth are
/// compared in the units SELF_INFO uses (kHz × 1000 and Hz). Null values
/// (not reported yet) are unknown.
SetupState presetState({int? freq, int? bwHz, int? sf, int? cr}) {
  if (freq == null || bwHz == null || sf == null || cr == null) {
    return SetupState.unknown;
  }
  final p = nodakMeshPreset;
  return freq == p.frequencyHz &&
          bwHz == p.bandwidth.hz &&
          sf == p.spreadingFactor.value &&
          cr == p.codingRate.value
      ? SetupState.done
      : SetupState.todo;
}

/// Whether a channel slot holds `#nodakmesh` (matched by key, so a renamed
/// slot still counts). Unknown until the channels have loaded.
SetupState channelState({
  required List<Channel> channels,
  required bool loaded,
}) {
  final psk = Channel.derivePskFromHashtag(nodakMeshChannelName);
  final hex = Channel(index: 0, name: '', psk: psk).pskHex;
  if (channels.any((c) => c.pskHex == hex)) return SetupState.done;
  return loaded ? SetupState.todo : SetupState.unknown;
}

/// The first free channel slot, as the Channels screen picks it.
int? freeChannelSlot(List<Channel> channels, int maxChannels, Set<int> held) {
  final used = {...channels.map((c) => c.index), ...held};
  for (var i = 0; i < maxChannels; i++) {
    if (!used.contains(i)) return i;
  }
  return null;
}
