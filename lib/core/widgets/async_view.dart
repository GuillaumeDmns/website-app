import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/panel_scope.dart';
import '../../app/routes.dart';
import '../../l10n/l10n.dart';
import '../api/api_exception.dart';
import '../map/map_overlay.dart';
import 'page_back_button.dart';
import 'skeleton.dart';

/// Renders an [AsyncValue]: grey cards of the content's shape while loading the first time ([loading] instead), error
/// with retry, then [data]. Keeps showing the previous data while refreshing.
class AsyncView<T> extends StatelessWidget {
  const AsyncView({super.key, required this.value, required this.data, this.onRetry, this.loading, this.page = false});

  final AsyncValue<T> value;
  final Widget Function(T data) data;
  final VoidCallback? onRetry;
  final Widget? loading;

  /// The whole of a page: loading or failed, it is still a list for the bottom sheet, which can't move without one (not
  /// even by its handle), led by the back button its title will have (a stop out of reach had no way out on a computer)
  final bool page;

  @override
  Widget build(BuildContext context) {
    Widget paged(Widget child) => page ? ListView(controller: PanelScrollScope.of(context), children: [
      const Padding(
        padding: EdgeInsets.only(left: 4),
        child: Align(alignment: Alignment.centerLeft, child: PageBackButton()),
      ),
      child,
    ]) : child;
    return value.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      data: data,
      loading: () => paged(loading ?? const SkeletonCards()),
      error: (error, _) => paged(ErrorMessage(message: error.toString(), error: error, onRetry: onRetry)),
    );
  }
}

/// Error with retry; with a sign-in button when signing in lifts a limit of the use without account
class ErrorMessage extends ConsumerWidget {
  const ErrorMessage({super.key, required this.message, this.error, this.onRetry});

  final String message;

  /// The error itself, when there is one
  final Object? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signInHelps = error is ApiException && (error as ApiException).signInHelps;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center),
          if (signInHelps) ...[
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => context.go(Routes.signIn(ref.read(routerLocationProvider))),
              child: Text(context.l10n.signInAction),
            ),
          ] else if (onRetry != null) ...[
            const SizedBox(height: 8),
            TextButton(onPressed: onRetry, child: Text(context.l10n.retry)),
          ],
        ],
      ),
    );
  }
}
