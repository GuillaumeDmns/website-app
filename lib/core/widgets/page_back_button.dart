import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../l10n/l10n.dart';

/// Leads a page's title: back to the page under it, the home page when there is none (a shared link, a page of the web
/// reloaded: popping the only page is an error of go_router, the button did nothing)
class PageBackButton extends StatelessWidget {
  const PageBackButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: context.l10n.back,
        icon: const Icon(Icons.arrow_back),
        onPressed: () => context.canPop() ? context.pop() : context.go(Routes.home),
      );
}
