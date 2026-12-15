import 'package:flutter/material.dart';
import '../core/ui/app_loading.dart';

import '../core/localization/app_localizations.dart';
import '../core/theme/app_theme.dart';
import '../services/app_content_service.dart';
import '../services/installed_app_version.dart';

class AppContentPage extends StatefulWidget {
  const AppContentPage({
    super.key,
    required this.section,
    required this.fallbackTitle,
  });

  final AppContentSection section;
  final String fallbackTitle;

  @override
  State<AppContentPage> createState() => _AppContentPageState();
}

class _AppContentPageState extends State<AppContentPage> {
  Locale? _loadedLocale;
  Future<AppContentEntry>? _entryFuture;
  late final Future<String?> _installedVersion = loadInstalledAppVersion();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (_entryFuture == null || _loadedLocale != locale) {
      _loadedLocale = locale;
      _entryFuture = AppContentService.fetchEntry(
        section: widget.section,
        locale: locale,
      );
    }
  }

  Future<void> _refresh() async {
    final locale = Localizations.localeOf(context);
    final nextFuture = AppContentService.fetchEntry(
      section: widget.section,
      locale: locale,
      forceRefresh: true,
    );
    setState(() => _entryFuture = nextFuture);
    await nextFuture;
  }

  IconData _iconForSection(AppContentSection section) {
    return switch (section) {
      AppContentSection.supportSettings => Icons.support_agent_rounded,
      AppContentSection.privacyPolicy => Icons.privacy_tip_outlined,
      AppContentSection.securityPolicy => Icons.shield_outlined,
      AppContentSection.appSettings => Icons.info_outline_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.fallbackTitle;
    final icon = _iconForSection(widget.section);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(title: Text(title)),
      body: FutureBuilder<AppContentEntry>(
        future: _entryFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done &&
              !snapshot.hasData) {
            return const AppPageSkeleton(layout: AppSkeletonLayout.article);
          }
          if (snapshot.hasError && !snapshot.hasData) {
            return Center(
                child: AppLoadError(
                    message: AppLoadError.messageFor(context),
                    onRetry: _refresh));
          }

          final entry = snapshot.data;
          if (entry == null) {
            return Center(
              child: Text(
                context.tr('drawer.content_unavailable'),
                style: TextStyle(
                  color: AppTheme.colorsOf(context).textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: AppTheme.bouncingScrollPhysics,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Theme.of(context).colorScheme.primaryContainer,
                        Color.lerp(
                            Theme.of(context).colorScheme.primaryContainer,
                            Theme.of(context).colorScheme.surface,
                            0.22)!
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.25),
                        blurRadius: 18,
                        offset: const Offset(0, 9),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .onPrimaryContainer
                                .withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(icon,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            entry.title.isEmpty ? title : entry.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                if (widget.section == AppContentSection.appSettings) ...[
                  FutureBuilder<String?>(
                    future: _installedVersion,
                    builder: (context, version) => Text(
                      '${context.tr('drawer.installed_version')}: '
                      '${version.data ?? context.tr('drawer.version_unavailable')}',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    context.tr('drawer.published_version_info'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppTheme.colorsOf(context).shadow,
                        blurRadius: 14,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
                    child: Text(
                      entry.content.isEmpty &&
                              widget.section == AppContentSection.appSettings
                          ? context.tr('drawer.content_unavailable')
                          : entry.content,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface,
                        fontSize: 14.2,
                        fontWeight: FontWeight.w600,
                        height: 1.6,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
