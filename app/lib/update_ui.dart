import 'package:flutter/material.dart';

import 'theme.dart';
import 'updater.dart';
import 'widgets.dart';
import 'i18n.dart';

/// Compact card that appears on the dashboard when an update is available,
/// downloading, or ready. Hidden otherwise.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final u = UpdateController.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final info = u.info;
        const visible = {
          UpdateStatus.available,
          UpdateStatus.downloading,
          UpdateStatus.ready,
          UpdateStatus.needsPermission,
          UpdateStatus.installing,
        };
        if (info == null || !visible.contains(u.status)) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Material(
            color: Brand.orangeSoft,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => showUpdateSheet(context),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(color: Brand.orange, borderRadius: BorderRadius.circular(12)),
                    child: const Icon(Icons.system_update_rounded, color: Colors.white, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_title(u.status, info.version),
                          style: const TextStyle(fontWeight: FontWeight.w700, color: Brand.navy, fontSize: 14.5)),
                      const SizedBox(height: 4),
                      if (u.status == UpdateStatus.downloading)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: LinearProgressIndicator(
                            value: u.progress == 0 ? null : u.progress,
                            minHeight: 5,
                            color: Brand.orange,
                            backgroundColor: Colors.white,
                          ),
                        )
                      else
                        Text(_subtitle(u.status),
                            style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500)),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.chevron_right_rounded, color: Brand.navy),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }

  static String _title(UpdateStatus s, String v) => switch (s) {
        UpdateStatus.downloading => tr('Downloading version {v}…', {'v': v}),
        UpdateStatus.ready => tr('Version {v} is ready to install', {'v': v}),
        UpdateStatus.installing => tr('Installing version {v}…', {'v': v}),
        _ => tr('Version {v} is available', {'v': v}),
      };

  static String _subtitle(UpdateStatus s) => switch (s) {
        UpdateStatus.ready => tr('Tap to install now'),
        UpdateStatus.needsPermission => tr('Allow installs to continue'),
        UpdateStatus.installing => tr('Follow the system prompt'),
        _ => tr('Tap to see what’s new'),
      };
}

bool _sheetOpen = false;

/// Bottom sheet with release notes and the download/install action.
/// Mandatory updates can't be dismissed.
Future<void> showUpdateSheet(BuildContext context) async {
  final u = UpdateController.instance;
  if (_sheetOpen || u.info == null) return;
  _sheetOpen = true;
  final mandatory = u.info!.mandatory;
  try {
    await showModalBottomSheet<void>(
      context: context,
      isDismissible: !mandatory,
      enableDrag: !mandatory,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => PopScope(canPop: !mandatory, child: const _UpdateSheet()),
    );
  } finally {
    _sheetOpen = false;
  }
}

class _UpdateSheet extends StatelessWidget {
  const _UpdateSheet();

  @override
  Widget build(BuildContext context) {
    final u = UpdateController.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final info = u.info;
        if (info == null) return const SizedBox(height: 120);
        final busy = u.status == UpdateStatus.downloading || u.status == UpdateStatus.installing;

        Widget action;
        switch (u.status) {
          case UpdateStatus.downloading:
            action = Column(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: u.progress == 0 ? null : u.progress,
                  minHeight: 8,
                  color: Brand.orange,
                  backgroundColor: Brand.orangeSoft,
                ),
              ),
              const SizedBox(height: 10),
              Text(tr('Downloading… {p}%', {'p': (u.progress * 100).round()}),
                  style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600)),
            ]);
          case UpdateStatus.ready:
          case UpdateStatus.installing:
            action = FilledButton.icon(
              onPressed: busy ? null : u.install,
              icon: const Icon(Icons.install_mobile_rounded),
              label: Text(busy ? tr('Installing…') : tr('Install update')),
            );
          case UpdateStatus.needsPermission:
            action = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(
                tr('To install updates, allow Noolflow to “Install unknown apps”. You only need to do this once.'),
                style: TextStyle(color: Brand.textMuted, height: 1.4),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: u.openInstallPermissionSettings,
                icon: const Icon(Icons.settings_rounded),
                label: Text(tr('Open settings')),
              ),
            ]);
          case UpdateStatus.error:
            action = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(tr(u.error ?? 'Something went wrong.'), style: const TextStyle(color: Brand.error, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              FilledButton.icon(onPressed: u.download, icon: const Icon(Icons.refresh_rounded), label: Text(tr('Try again'))),
            ]);
          default:
            action = FilledButton.icon(
              onPressed: u.download,
              icon: const Icon(Icons.download_rounded),
              label: Text(tr('Download update · {size}', {'size': formatBytes(info.size)})),
            );
        }

        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (!info.mandatory)
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(color: Brand.border, borderRadius: BorderRadius.circular(99)),
                  ),
                ),
              const SizedBox(height: 20),
              Row(children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Brand.orangeSoft, borderRadius: BorderRadius.circular(16)),
                  child: const Icon(Icons.rocket_launch_rounded, color: Brand.orange, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(info.mandatory ? tr('Update required') : tr('New version available'),
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Brand.navy)),
                    const SizedBox(height: 2),
                    Text(tr('Version {v} · {size}', {'v': info.version, 'size': formatBytes(info.size)}),
                        style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600)),
                  ]),
                ),
              ]),
              const SizedBox(height: 18),
              if (info.mandatory)
                Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(tr('This update is required to keep using Noolflow.'),
                      style: TextStyle(color: Brand.navy, fontWeight: FontWeight.w600)),
                ),
              if (info.notes.trim().isNotEmpty) ...[
                const Text("What's new", style: TextStyle(fontWeight: FontWeight.w700, color: Brand.navy)),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                    child: Text(info.notes, style: const TextStyle(color: Brand.textMuted, height: 1.5)),
                  ),
                ),
                const SizedBox(height: 20),
              ],
              action,
              if (!info.mandatory && !busy) ...[
                const SizedBox(height: 6),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: TextButton.styleFrom(foregroundColor: Brand.textMuted),
                  child: Text(tr('Later')),
                ),
              ],
            ]),
          ),
        );
      },
    );
  }
}

/// Wraps the whole app. While a required update is pending it covers everything
/// with a full-screen "Update required" page, so the app can't be used until the
/// update is installed. It sits above the navigator, so signing in/out or opening
/// other screens can't dismiss it.
class UpdateGate extends StatelessWidget {
  final Widget child;
  const UpdateGate({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: UpdateController.instance,
        builder: (context, _) => Stack(children: [
          child,
          if (UpdateController.instance.mustUpdate) const Positioned.fill(child: UpdateRequiredScreen()),
        ]),
      );
}

class UpdateRequiredScreen extends StatelessWidget {
  const UpdateRequiredScreen({super.key});

  // Rebuilds itself as the download progresses and finishes (the gate holds this
  // as a const widget, so it must listen on its own).
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: UpdateController.instance, builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final u = UpdateController.instance;
    final info = u.info;
    if (info == null) return const SizedBox.shrink();

    Widget action;
    switch (u.status) {
      case UpdateStatus.ready:
        action = FilledButton.icon(
          onPressed: u.install,
          icon: const Icon(Icons.install_mobile_rounded),
          label: Text(tr('Install update')),
        );
      case UpdateStatus.installing:
        action = FilledButton.icon(
          onPressed: null,
          icon: const Icon(Icons.install_mobile_rounded),
          label: Text(tr('Installing…')),
        );
      case UpdateStatus.needsPermission:
        action = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            tr('To install updates, allow Noolflow to “Install unknown apps”. You only need to do this once.'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Brand.textMuted, height: 1.4),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: u.openInstallPermissionSettings,
            icon: const Icon(Icons.settings_rounded),
            label: Text(tr('Open settings')),
          ),
        ]);
      case UpdateStatus.error:
        action = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr(u.error ?? 'Something went wrong.'),
              textAlign: TextAlign.center, style: const TextStyle(color: Brand.error, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          FilledButton.icon(
              onPressed: u.download, icon: const Icon(Icons.refresh_rounded), label: Text(tr('Try again'))),
        ]);
      case UpdateStatus.downloading:
        action = Column(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: u.progress == 0 ? null : u.progress,
              minHeight: 8,
              color: Brand.orange,
              backgroundColor: Brand.orangeSoft,
            ),
          ),
          const SizedBox(height: 10),
          Text(tr('Downloading… {p}%', {'p': (u.progress * 100).round()}),
              style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600)),
        ]);
      default:
        action = FilledButton.icon(
          onPressed: u.download,
          icon: const Icon(Icons.download_rounded),
          label: Text(tr('Download update · {size}', {'size': formatBytes(info.size)})),
        );
    }

    return Material(
      color: Colors.white,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Center(child: BrandLogo(size: 84)),
                const SizedBox(height: 24),
                Text(tr('Update required'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Brand.navy, fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
                const SizedBox(height: 8),
                Text(tr('This update is required to keep using Noolflow.'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Brand.textMuted, fontSize: 15, fontWeight: FontWeight.w500, height: 1.4)),
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(color: Brand.background, borderRadius: BorderRadius.circular(16), border: Border.all(color: Brand.border)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      const Icon(Icons.rocket_launch_rounded, color: Brand.orange, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(tr('Version {v} · {size}', {'v': info.version, 'size': formatBytes(info.size)}),
                            style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800)),
                      ),
                    ]),
                    if (info.notes.trim().isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(info.notes, style: const TextStyle(color: Brand.textMuted, height: 1.5)),
                    ],
                  ]),
                ),
                const SizedBox(height: 24),
                action,
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
