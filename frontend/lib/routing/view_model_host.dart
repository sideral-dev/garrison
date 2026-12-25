import 'package:flutter/widgets.dart';

/// A widget that creates a view model when its screen appears and disposes it when
/// the screen goes.
///
/// A route's builder can run many times; the view model must be made once.
final class const ViewModelHost<T extends ChangeNotifier>({
  super.key,
  required final T Function(BuildContext context) create,
  required final Widget Function(BuildContext context, T viewModel) builder,
}) extends StatefulWidget {
  @override
  State<ViewModelHost<T>> createState() => _ViewModelHostState<T>();
}

final class _ViewModelHostState<T extends ChangeNotifier>
    extends State<ViewModelHost<T>> {
  late final T _viewModel = widget.create(context);

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _viewModel);
}
