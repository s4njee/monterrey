import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'data/local_library.dart';
import 'data/session.dart';
import 'pages/common.dart';
import 'pages/connect_page.dart';
import 'pages/library_page.dart';
import 'theme/accent.dart';
import 'theme/paper_theme.dart';

final _library = FutureProvider<LocalLibrary>((ref) async {
  final library = await LocalLibrary.open();
  ref.onDispose(library.close);
  return library;
});

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: _Launch()));
}

class _Launch extends ConsumerWidget {
  const _Launch();

  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(_library)
      .when(
        data: (library) => _MonterreyApp(library: library),
        error: (_, _) => MaterialApp(
          theme: buildPaperTheme(PaperTheme.day.accented(AppAccent.fallback)),
          darkTheme: buildPaperTheme(
            PaperTheme.night.accented(AppAccent.fallback),
          ),
          home: Scaffold(
            body: Center(
              child: InlineError(
                message: 'Your local library could not open.',
                onRetry: () => ref.invalidate(_library),
              ),
            ),
          ),
        ),
        loading: () => MaterialApp(
          theme: buildPaperTheme(PaperTheme.day.accented(AppAccent.fallback)),
          darkTheme: buildPaperTheme(
            PaperTheme.night.accented(AppAccent.fallback),
          ),
          home: const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          ),
        ),
      );
}

class _MonterreyApp extends StatefulWidget {
  const _MonterreyApp({required this.library});
  final LocalLibrary library;

  @override
  State<_MonterreyApp> createState() => _MonterreyAppState();
}

class _MonterreyAppState extends State<_MonterreyApp>
    with WidgetsBindingObserver {
  late final _session = Session(widget.library);
  late final _router = GoRouter(
    refreshListenable: _session,
    redirect: (context, state) {
      final String path;
      if (!_session.ready) {
        path = '/loading';
      } else if (_session.authenticated) {
        path = '/';
      } else {
        path = _session.server == null ? '/connect' : '/sign-in';
      }
      return state.matchedLocation == path ? null : path;
    },
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => LibraryPage(session: _session),
      ),
      GoRoute(
        path: '/connect',
        builder: (_, _) => ConnectPage(session: _session),
      ),
      GoRoute(
        path: '/sign-in',
        builder: (_, _) => ConnectPage(session: _session, signIn: true),
      ),
      GoRoute(
        path: '/loading',
        builder: (context, _) => Scaffold(
          body: Center(
            child: _session.startupError == null
                ? const CircularProgressIndicator()
                : InlineError(
                    message: _session.startupError!.message,
                    onRetry: _session.initialize,
                  ),
          ),
        ),
      ),
    ],
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.initialize();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.paused) {
      unawaited(_session.syncNow());
    }
    // Back from the background, perhaps on another network: home or away?
    if (state == AppLifecycleState.resumed) unawaited(_session.checkNetwork());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _router.dispose();
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) => MaterialApp.router(
      title: 'Cafe',
      debugShowCheckedModeBanner: false,
      theme: buildPaperTheme(PaperTheme.day.accented(_session.accent)),
      darkTheme: buildPaperTheme(PaperTheme.night.accented(_session.accent)),
      // Small text at WCAG AA when the OS asks for more contrast.
      highContrastTheme: buildPaperTheme(
        PaperTheme.dayHighContrast.accented(
          _session.accent,
          highContrast: true,
        ),
      ),
      highContrastDarkTheme: buildPaperTheme(
        PaperTheme.nightHighContrast.accented(
          _session.accent,
          highContrast: true,
        ),
      ),
      themeMode: _session.theme,
      // Reduce Motion: switch themes without the crossfade.
      themeAnimationDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : PaperMotion.themeCrossfade,
      routerConfig: _router,
    ),
  );
}
