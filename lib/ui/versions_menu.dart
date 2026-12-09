import 'package:material_ui/material_ui.dart';

import '../library/song_library.dart';
import '../library/song_query.dart';

/// A menu listing the variants of one song (used by library cards and the play page title).
class VersionsMenu extends StatelessWidget {
  const VersionsMenu({
    super.key,
    required this.variants,
    required this.onPick,
    required this.builder,
    this.current,
    this.onFavourite,
  });

  final List<SongEntry> variants;
  final ValueChanged<SongEntry> onPick;
  final Widget Function(BuildContext context, MenuController controller) builder;

  /// Ticked in the menu.
  final SongEntry? current;

  /// When set, each item gets a heart to toggle that variant's favourite.
  final ValueChanged<SongEntry>? onFavourite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    Widget cell(double width, String text, [TextStyle? style]) =>
        SizedBox(width: width, child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style));
    return MenuAnchor(
      menuChildren: [
        for (final v in variants)
          MenuItemButton(
            style: MenuItemButton.styleFrom(minimumSize: const Size(0, 48)),
            leadingIcon: Icon(v == current ? Icons.check : null),
            trailingIcon: onFavourite == null
                ? null
                : IconButton(
                    iconSize: 20,
                    tooltip: v.favourite ? 'Remove from favourites' : 'Add to favourites',
                    icon: Icon(v.favourite ? Icons.favorite : Icons.favorite_border),
                    color: v.favourite ? Colors.pink : theme.colorScheme.onSurfaceVariant,
                    onPressed: () => onFavourite!(v),
                  ),
            onPressed: () => onPick(v),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              cell(160, variantLabel(v, variants)),
              const SizedBox(width: 12),
              cell(64, '★' * v.difficulty + '☆' * (5 - v.difficulty), TextStyle(color: theme.colorScheme.tertiary)),
              const SizedBox(width: 12),
              cell(80, v.keyName, muted),
              cell(40, v.best == null ? '—' : '${(v.best! * 100).round()}%', muted),
            ]),
          ),
      ],
      builder: (context, controller, _) => builder(context, controller),
    );
  }
}
