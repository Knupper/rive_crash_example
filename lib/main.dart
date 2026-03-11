// Minimal reproduction for https://github.com/rive-app/rive-flutter/issues/615
//
// Mirrors the BaseApp structure using only public packages to isolate the trigger.
//
// HOW TO REPRODUCE
// ─────────────────
//  Broken  →  flutter run -d chrome         (or flutter build web)
//  Working →  flutter run -d chrome --wasm  (or flutter build web --wasm)

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:rive/rive.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RiveNative.init();
  runApp(const _BugApp());
}

// ─────────────────────────────────────────────────────────────────────────────
// Stub LoadingCubit
// starts in loading state, completes ~500ms later (simulates reference data load).
// ─────────────────────────────────────────────────────────────────────────────
class _LoadingCubit extends Cubit<bool> {
  _LoadingCubit() : super(true) {
    // maybe you need to adjust to reproduce the issue (100, 200, 300, etc. milliseconds)
    Future.delayed(const Duration(milliseconds: 100), () {
      if (!isClosed) emit(false);
    });
  }

  bool get isLoading => state;
}

// Wraps a Stream as a GoRouter refreshListenable (mirrors ViewRouter's refreshListenable).
class _GoRouterRefreshNotifier extends ChangeNotifier {
  _GoRouterRefreshNotifier(Stream<dynamic> stream) {
    _sub = stream.listen((_) => notifyListeners());
  }

  late final StreamSubscription<dynamic> _sub;

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// _BugApp
// ─────────────────────────────────────────────────────────────────────────────
class _BugApp extends StatefulWidget {
  const _BugApp();

  @override
  State<_BugApp> createState() => _BugAppState();
}

class _BugAppState extends State<_BugApp> {
  final _loadingCubit = _LoadingCubit();
  late final _GoRouterRefreshNotifier _refreshNotifier;
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _refreshNotifier = _GoRouterRefreshNotifier(_loadingCubit.stream);
    _router = GoRouter(
      refreshListenable: _refreshNotifier,
      initialLocation: '/loading',
      redirect: (context, state) {
        if (!_loadingCubit.isLoading && state.matchedLocation == '/loading') {
          return '/home';
        }
        return null;
      },
      routes: [
        GoRoute(path: '/loading', builder: (_, _) => const _LoadingPage()),
        GoRoute(path: '/home', builder: (_, _) => const _HomePage()),
      ],
    );
  }

  @override
  void dispose() {
    _refreshNotifier.dispose();
    _loadingCubit.close();
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _loadingCubit,
      child: BlocListener<_LoadingCubit, bool>(
        listener: (context, isLoading) {
          debugPrint('LoadingCubit: isLoading=$isLoading');
        },
        child: MaterialApp.router(
          title: 'Rive Bug #615',
          routerConfig: _router,
          builder: (context, child) => _ProgressOverlay(child: child ?? const SizedBox.shrink()),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// [G] _ProgressOverlay
// Shows the Rive animation while loading is true; disposes it when loading ends.
// This creates the race: animation starts loading at t=0, gets disposed at t=100ms.
// In DDC the .riv load takes >100ms → FileLoader.dispose() nulls _loadCompleter
// mid-load → _loadCompleter!.completeError(e) throws "Unexpected null value".
// ─────────────────────────────────────────────────────────────────────────────
class _ProgressOverlay extends StatelessWidget {
  const _ProgressOverlay({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        BlocBuilder<_LoadingCubit, bool>(
          builder: (_, isLoading) => isLoading ? const _RiveAnimation() : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Rive animation widget
// Uses Factory.rive (Rive-native WASM renderer) + SingleAnimationPainter,
// exactly as production does.
// ─────────────────────────────────────────────────────────────────────────────
class _RiveAnimation extends StatefulWidget {
  const _RiveAnimation();

  @override
  State<_RiveAnimation> createState() => _RiveAnimationState();
}

class _RiveAnimationState extends State<_RiveAnimation> {
  late final FileLoader _fileLoader;
  late final SingleAnimationPainter _painter;

  @override
  void initState() {
    super.initState();
    _fileLoader = FileLoader.fromAsset('assets/off_road_car.riv', riveFactory: Factory.rive);
    _painter = SingleAnimationPainter('idle');
  }

  @override
  void dispose() {
    _painter.dispose();
    _fileLoader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox(
        width: 200,
        height: 200,
        child: RiveWidgetBuilder(
          fileLoader: _fileLoader,
          onFailed: (error, stackTrace) {
            debugPrint('Rive failed: $error\n$stackTrace');
          },
          builder: (context, state) => switch (state) {
            RiveLoading() => const SizedBox.shrink(),
            RiveFailed(:final error) => Center(
              child: Text('$error', style: const TextStyle(color: Colors.red)),
            ),
            RiveLoaded(:final file) => RiveFileWidget(file: file, painter: _painter),
          },
        ),
      ),
    );
  }
}

class _LoadingPage extends StatelessWidget {
  const _LoadingPage();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}

class _HomePage extends StatelessWidget {
  const _HomePage();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Text('Loading complete.\nIf the app crashed, bug #615 is confirmed.', textAlign: TextAlign.center),
      ),
    );
  }
}
