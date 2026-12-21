import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/icons/icons.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/views/profiles/add.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_new_shapes/material_new_shapes.dart';
import 'package:material_ui/material_ui.dart'
    hide MaterialShapes, RoundedPolygon;

import 'profile_detail.dart';

class PhoneStatusCard extends ConsumerWidget {
  const PhoneStatusCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final localizations = context.appLocalizations;
    final colors = context.colorScheme;
    final profile = ref.watch(currentProfileProvider);
    final running = ref.watch(isStartProvider);
    final suspended = running && ref.watch(suspendProvider);
    final runTime = ref.watch(runTimeProvider);
    final mode = ref.watch(
      patchClashConfigProvider.select((state) => state.mode),
    );
    final status = suspended
        ? localizations.suspended
        : running
        ? localizations.enabled
        : localizations.disabled;
    final action = profile == null
        ? localizations.addProfile
        : running
        ? localizations.stop
        : localizations.start;
    return Material(
      shape: AppShape.xxl,
      clipBehavior: Clip.antiAlias,
      color: colors.surfaceContainer,
      child: Stack(
        children: [
          PositionedDirectional(
            top: -44,
            end: -52,
            width: 192,
            height: 192,
            child: ClipPath(
              clipper: _CookieClipper(MaterialShapes.cookie12Sided),
              child: ColoredBox(color: colors.primary.withValues(alpha: 0.11)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    Flexible(
                      child: InfoHeader(
                        padding: EdgeInsets.zero,
                        info: Info(
                          label: localizations.status,
                          glyph: AppGlyphs.speed,
                        ),
                      ),
                    ),
                    Flexible(
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: AppShape.full,
                          color: running && !suspended
                              ? colors.success.withValues(alpha: 0.18)
                              : colors.surfaceContainerHighest,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          child: Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.textTheme.labelMedium,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            localizations.runTime,
                            style: context.textTheme.bodySmall,
                          ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              getTimeText(runTime),
                              style: context
                                  .textTheme
                                  .headlineMedium
                                  ?.toSoftBold
                                  .copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ClipPath(
                      clipper: _CookieClipper(
                        running
                            ? MaterialShapes.cookie9Sided
                            : MaterialShapes.circle,
                      ),
                      child: IconButton.filled(
                        tooltip: action,
                        iconSize: 32,
                        style: IconButton.styleFrom(
                          fixedSize: const Size.square(76),
                          shape: AppShape.none,
                          backgroundColor: colors.primary,
                          foregroundColor: colors.onPrimary,
                        ),
                        onPressed: profile == null
                            ? showAddProfilePage
                            : ref
                                  .read(commonActionProvider.notifier)
                                  .toggleRunning,
                        icon: GlyphIcon(
                          profile == null
                              ? AppGlyphs.add
                              : suspended
                              ? AppGlyphs.wifiOff
                              : AppGlyphs.playPause(running ? 1 : 0),
                          fill: 1,
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  spacing: 12,
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: AppRadius.sm,
                        onTap: profile == null
                            ? showAddProfilePage
                            : () => showProfileDetailSheet(context),
                        child: _StatusValue(
                          label: localizations.profile,
                          value: profile?.realLabel ?? localizations.addProfile,
                        ),
                      ),
                    ),
                    Flexible(
                      child: _StatusValue(
                        label: localizations.outboundMode,
                        value: mode.label,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CookieClipper extends CustomClipper<Path> {
  const _CookieClipper(this.shape);

  final RoundedPolygon shape;

  @override
  Path getClip(Size size) => shape.toPath().transform(
    Matrix4.diagonal3Values(size.width, size.height, 1).storage,
  );

  @override
  bool shouldReclip(_CookieClipper oldClipper) => oldClipper.shape != shape;
}

class _StatusValue extends StatelessWidget {
  const _StatusValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.textTheme.bodySmall),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.textTheme.titleSmall?.toSoftBold,
        ),
      ],
    );
  }
}

class PhoneNetworkSpeed extends ConsumerWidget {
  const PhoneNetworkSpeed({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final localizations = context.appLocalizations;
    final rates = ref.watch(trafficsProvider);
    final total = ref.watch(totalTrafficProvider);
    final latest = rates.list.safeLast(const Traffic());
    return CommonCard(
      shape: AppShape.xxl,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          InfoHeader(
            padding: EdgeInsets.zero,
            info: Info(
              label: localizations.networkSpeed,
              glyph: AppGlyphs.speed,
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Expanded(
                child: _TrafficTile(
                  label: localizations.upload,
                  glyph: AppGlyphs.arrowUp,
                  rate: latest.up,
                  total: total.up,
                  chart: LineChart(
                    values: [for (final item in rates.list) item.up.toDouble()],
                    revision: rates.revision,
                    capacity: rates.maxLength,
                    minScale: 8 * 1024,
                    color: context.colorScheme.tertiary,
                  ),
                ),
              ),
              Expanded(
                child: _TrafficTile(
                  label: localizations.download,
                  glyph: AppGlyphs.arrowDown,
                  rate: latest.down,
                  total: total.down,
                  chart: LineChart(
                    values: [
                      for (final item in rates.list) item.down.toDouble(),
                    ],
                    revision: rates.revision,
                    capacity: rates.maxLength,
                    minScale: 8 * 1024,
                    color: context.colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TrafficTile extends StatelessWidget {
  const _TrafficTile({
    required this.label,
    required this.glyph,
    required this.rate,
    required this.total,
    required this.chart,
  });

  final String label;
  final Glyph glyph;
  final num rate;
  final num total;
  final Widget chart;

  @override
  Widget build(BuildContext context) {
    return Material(
      shape: AppShape.lg,
      clipBehavior: Clip.antiAlias,
      color: context.colorScheme.surfaceContainerHighest,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  spacing: 4,
                  children: [
                    GlyphIcon(glyph, size: 14),
                    Flexible(
                      child: Text(label, style: context.textTheme.labelMedium),
                    ),
                  ],
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '${rate.traffic.show}/s',
                    style: context.textTheme.titleLarge?.toSoftBold,
                  ),
                ),
                Text(
                  '${context.appLocalizations.total} ${total.traffic.show}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.textTheme.labelSmall,
                ),
              ],
            ),
          ),
          SizedBox(height: 36, child: chart),
        ],
      ),
    );
  }
}
