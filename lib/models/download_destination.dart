/// Where a new download's audio lands.
///
/// The destination is resolved once, when a track joins the download queue,
/// and rides with the queue item so an interruption or a settings change
/// mid-download cannot silently reroute the bytes: an item that started
/// toward Google Drive finishes there, or restarts from scratch on retry —
/// never half-lands in two places.
enum DownloadDestination {
  /// The device's own storage (app folder, SAF folder) — the classic
  /// Mornye behavior, with Auto-push available afterwards.
  device,

  /// A `network://` storage destination: SMB, WebDAV, Subsonic share.
  /// The audio is staged in app-private storage, uploaded, then the
  /// staged copy is deleted; the history row points at the network path.
  network,

  /// Google Drive through the direct-streaming pipeline. The transfer
  /// feeds the download's bytes into a Drive resumable upload session,
  /// deletes the staged file the moment Drive confirms the final chunk,
  /// and registers the track in history against its
  /// `network://drive/<fileId>~<fileName>` source so playback streams
  /// from the cloud and no local audio file is kept.
  googleDrive,
}

/// Resolves the destination a new queue item downloads toward.
///
/// Direct Google Drive streaming takes precedence when it is on and the
/// account is connected: it is the explicit newer opt-in, and its
/// "no local audio kept" contract would be quietly broken by a leftover
/// network folder routing items to NAS first. When Drive is off or
/// signed out, the network folder (if one is selected) applies, else the
/// device's own storage.
DownloadDestination resolveDownloadDestination({
  required String networkDownloadFolder,
  required bool driveDirectStreaming,
  required bool driveConnected,
}) {
  if (driveDirectStreaming && driveConnected) {
    return DownloadDestination.googleDrive;
  }
  if (networkDownloadFolder.trim().isNotEmpty) {
    return DownloadDestination.network;
  }
  return DownloadDestination.device;
}
