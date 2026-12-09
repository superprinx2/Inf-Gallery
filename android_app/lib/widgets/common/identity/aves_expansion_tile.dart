import 'package:aves/sync/gi_style.dart';
import 'package:aves/theme/durations.dart';
import 'package:aves/theme/themes.dart';
import 'package:aves/widgets/common/basic/divider.dart';
import 'package:aves/widgets/common/identity/highlight_title.dart';
import 'package:aves/widgets/settings/language/locales.dart';
import 'package:expansion_tile_card/expansion_tile_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class const AvesExpansionTile({
  super.key,
  String? value,
  final Widget? leading,
  required final String title,
  final Widget? trailing,
  required final KnownLocale? locale,
  final Color? highlightColor,
  final ValueNotifier<String?>? expandedNotifier,
  final bool initiallyExpanded = false,
  final bool showHighlight = true,
  /// Estilo de Inf Gallery: tarjeta redondeada, título en negrita y subtítulo.
  final bool giStyle = false,
  final String? subtitle,
  required final List<Widget> children,
}) extends StatelessWidget {
  final String value = value ?? title;

  @override
  Widget build(BuildContext context) {
    final enabled = children.isNotEmpty == true;
    Widget titleChild = HighlightTitle(
      title: title,
      locale: locale,
      color: highlightColor,
      enabled: enabled,
      showHighlight: showHighlight,
    );
    if (giStyle) {
      final textTheme = Theme.of(context).textTheme;
      titleChild = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, letterSpacing: .1)),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(subtitle!, style: textTheme.bodySmall?.copyWith(color: textTheme.bodySmall?.color?.withValues(alpha: .7))),
            ),
        ],
      );
    }
    final _leading = leading;
    final _trailing = trailing;
    if (_leading != null || _trailing != null) {
      titleChild = Row(
        children: [
          if (_leading != null) ...[
            _leading,
            SizedBox(width: giStyle ? 14 : 8),
          ],
          Expanded(child: titleChild),
          if (_trailing != null) ...[
            const SizedBox(width: 8),
            _trailing,
          ],
        ],
      );
    }

    final animationDuration = context.select<DurationsData, Duration>((v) => v.expansionTileAnimation);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return ExpansionTileCard(
      // key is expected by test driver
      key: Key('tilecard-$value'),
      value: value,
      expandedNotifier: expandedNotifier,
      title: titleChild,
      expandable: enabled,
      initiallyExpanded: initiallyExpanded,
      finalPadding: giStyle ? const EdgeInsets.symmetric(vertical: 6.0, horizontal: 4) : const EdgeInsets.symmetric(vertical: 6.0),
      initialPadding: giStyle ? const EdgeInsets.symmetric(vertical: 5.0, horizontal: 4) : EdgeInsets.zero,
      contentPadding: giStyle ? const EdgeInsets.symmetric(horizontal: 14, vertical: 6) : null,
      borderRadius: giStyle ? const BorderRadius.all(Radius.circular(20)) : const BorderRadius.all(Radius.circular(8.0)),
      elevation: giStyle ? 0 : 2.0,
      baseColor: giStyle ? giCardColor(context) : Themes.firstLayerColor(context),
      expandedColor: giStyle ? giCardColor(context) : null,
      expandedTextColor: colorScheme.onSurface,
      duration: animationDuration,
      shadowColor: theme.shadowColor,
      child: Column(
        crossAxisAlignment: .start,
        children: [
          const ThinDivider(),
          const SizedBox(height: 4),
          if (enabled) ...children,
        ],
      ),
    );
  }
}
