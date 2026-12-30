import 'package:flutter/material.dart';

/// Deux écrans côte à côte, que le doigt fait glisser (§3.8).
///
/// L'accueil et les reels sont voisins : on passe de l'un à l'autre d'un
/// glissement, comme sur Instagram, et la barre d'onglets reste d'accord avec
/// ce qu'on voit. Toucher l'onglet fait la même chose, en animé — les deux
/// gestes doivent mener au même endroit, sinon la barre ment.
///
/// Le sens du glissement n'est pas écrit ici : `PageView` suit celui de la
/// lecture. En arabe, la page suivante est donc à gauche, ce qui est le sens
/// attendu dans toute l'app.
class SwipePager extends StatefulWidget {
  const SwipePager({
    super.key,
    required this.index,
    required this.onIndexChanged,
    required this.builders,
  });

  /// Page demandée de l'extérieur, par la barre d'onglets.
  final int index;

  /// Page atteinte au doigt, à reporter dans la barre.
  final ValueChanged<int> onIndexChanged;

  /// Construites à la demande : l'écran voisin ne se monte qu'au moment où le
  /// glissement commence, sinon on chargerait les reels de chaque ouverture de
  /// l'app.
  final List<WidgetBuilder> builders;

  @override
  State<SwipePager> createState() => _SwipePagerState();
}

class _SwipePagerState extends State<SwipePager> {
  late final PageController _pages = PageController(initialPage: widget.index);

  @override
  void didUpdateWidget(SwipePager old) {
    super.didUpdateWidget(old);
    if (widget.index == old.index) return;
    // Le contrôleur n'est attaché qu'après la première image : animer trop tôt
    // lèverait une exception au lieu de changer de page.
    if (!_pages.hasClients) return;
    // Déjà sur la bonne page : c'est notre propre glissement qui revient par
    // la barre d'onglets, et le relancer saccaderait l'animation en cours.
    if (_pages.page?.round() == widget.index) return;
    _pages.animateToPage(
      widget.index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PageView.builder(
      controller: _pages,
      itemCount: widget.builders.length,
      onPageChanged: widget.onIndexChanged,
      itemBuilder: (context, i) => widget.builders[i](context),
    );
  }
}
