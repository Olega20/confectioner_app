import 'package:material_ui/material_ui.dart';

/// Keep frequent catalog actions visible on normal screens, but preserve
/// space for the actual product name on phones and at large text scales.
class ProductionCatalogTrailingActions extends StatelessWidget {
  const ProductionCatalogTrailingActions({
    super.key,
    required this.favorite,
    required this.onConfigure,
    required this.onToggleFavorite,
    this.configurationLabel = 'Настройки организации и складов',
    this.opening = false,
    this.showNavigation = false,
  });

  final bool favorite;
  final VoidCallback onConfigure;
  final VoidCallback onToggleFavorite;
  final String configurationLabel;
  final bool opening;
  final bool showNavigation;

  @override
  Widget build(BuildContext context) {
    final compact =
        MediaQuery.sizeOf(context).width < 380 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    final favoriteLabel = favorite ? 'Убрать из избранного' : 'В избранное';
    final favoriteIcon = Icon(
      favorite ? Icons.star : Icons.star_border,
      color: favorite ? Theme.of(context).colorScheme.primary : null,
    );
    final Widget actions = compact
        ? PopupMenuButton<String>(
            tooltip: 'Действия с позицией',
            onSelected: (action) {
              if (action == 'configure') onConfigure();
              if (action == 'favorite') onToggleFavorite();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'configure',
                child: Text(configurationLabel),
              ),
              PopupMenuItem(value: 'favorite', child: Text(favoriteLabel)),
            ],
            icon: Icon(favorite ? Icons.star : Icons.more_vert),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: configurationLabel,
                onPressed: onConfigure,
                icon: const Icon(Icons.tune),
              ),
              IconButton(
                tooltip: favoriteLabel,
                onPressed: onToggleFavorite,
                icon: favoriteIcon,
              ),
            ],
          );
    if (!showNavigation) return actions;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        actions,
        if (opening)
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else if (!compact)
          const Icon(Icons.chevron_right),
      ],
    );
  }
}
