import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'data/device_library.dart';
import 'data/device_lock.dart';
import 'data/home_widget.dart';
import 'data/incoming_files.dart';
import 'data/local_library.dart';
import 'data/session.dart';
import 'pages/common.dart';
import 'pages/connect_page.dart';
import 'pages/library_page.dart';
import 'pages/lock_screen.dart';
import 'pages/open_books.dart';
import 'pages/reader_page.dart';
import 'still_binding.dart';
import 'theme/accent.dart';
import 'theme/paper_theme.dart';

final _library = FutureProvider<LocalLibrary>((ref) async {
  final library = await LocalLibrary.open();
  ref.onDispose(library.close);
  return library;
});

void main() {
  StillBinding.ensureInitialized();
  // The unrar package names UnRAR's licence without including it.
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
      const ['UnRAR'],
      await rootBundle.loadString('vendor/unrar/third_party/unrar/license.txt'),
    );
  });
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
  late final _device = DeviceLibrary(widget.library);
  final _files = const IncomingFiles();
  final _homeWidget = HomeWidget();
  final _navigator = GlobalKey<NavigatorState>();

  /// Lots of files from other apps, taken in turn (B11.2, B11.3).
  Future<void> _incoming = Future.value();

  late final _router = GoRouter(
    navigatorKey: _navigator,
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
        // Another server's library starts afresh.
        builder: (_, _) => ListenableBuilder(
          listenable: _session,
          builder: (_, _) => LibraryPage(
            key: ValueKey(_session.account),
            session: _session,
            device: _device,
          ),
        ),
      ),
      GoRoute(
        path: '/connect',
        builder: (_, _) => ConnectPage(session: _session, device: _device),
      ),
      GoRoute(
        path: '/sign-in',
        builder: (_, _) =>
            ConnectPage(session: _session, device: _device, signIn: true),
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
    _homeWidget.follow([_session, _device]);
    unawaited(_start());
  }

  Future<void> _start() async {
    await _session.appLock.load();
    await _session.initialize();
    if (!mounted) return;
    await _files.listen((files) {
      _incoming = _incoming.then((_) => _take(files)).catchError((Object _) {});
    });
    if (!mounted) return;
    await _homeWidget.listen((book) {
      _incoming = _incoming
          .then((_) => _continue(book))
          .catchError((Object _) {});
    });
    if (mounted && !_session.authenticated) {
      // The library offers its own once it's loaded.
      try {
        await _device.open();
      } catch (_) {
        return;
      }
      if (_session.authenticated || !mounted) return;
      _device.continueReading.value = _device.books
          .where((book) => book.opened > 0 && book.status != 'finished')
          .firstOrNull;
    }
  }

  /// Opens the book with this [id], tapped on the home screen (B12.7).
  Future<void> _continue(String id) async {
    // Left open when Cafe was put away: it's there already.
    if (ReaderPage.reading?.id == id) return;
    final first = await _firstPage();
    if (first == null || !first.mounted) return;
    await continueBook(first, _device, _session, id);
  }

  Future<void> _take(List<IncomingFile> files) async {
    final first = await _firstPage();
    if (first == null || !first.mounted) return;
    await takeIncoming(first, _device, _session, files);
  }

  /// The library, or where to sign in, with everything over it closed.
  Future<BuildContext?> _firstPage() async {
    // Someone who shares two books in a row gets both.
    await uploadsShown;
    // The page to start from, once its route is there.
    await WidgetsBinding.instance.endOfFrame;
    final navigator = _navigator.currentState;
    if (!mounted || navigator == null) return null;
    // Only one book is open at a time: the one being read keeps its place.
    navigator.popUntil((route) => route.isFirst);
    await WidgetsBinding.instance.endOfFrame;
    return navigator.mounted ? navigator.context : null;
  }

  /// When the app went out of sight. By the clock on the wall: a stopwatch
  /// stands still while the device sleeps.
  DateTime? _away;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _away = DateTime.now();
    } else if (state == AppLifecycleState.resumed && _away != null) {
      // A clock that was set back locks too.
      final away = DateTime.now().difference(_away!);
      _away = null;
      if (away >= lockAfter || away.isNegative) {
        _session.appLock.lock();
        unawaited(_session.private.lock());
      }
    }
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.paused) {
      unawaited(_session.syncNow());
    }
    if (state == AppLifecycleState.paused) {
      unawaited(_homeWidget.placeChanged());
    }
    // Back from the background, perhaps on another network: home or away?
    if (state == AppLifecycleState.resumed) unawaited(_session.checkNetwork());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _files.stop();
    _homeWidget.stop();
    _router.dispose();
    _device.dispose();
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      // Black on white, with nothing moving (B12.7).
      final eInk = _session.eInk;
      StillBinding.ensureInitialized().still = eInk;
      ThemeData theme(PaperTheme paper, {bool highContrast = false}) =>
          buildPaperTheme(
            eInk
                ? PaperTheme.eInk
                : paper.accented(_session.accent, highContrast: highContrast),
          );
      return MaterialApp.router(
        title: 'Cafe',
        debugShowCheckedModeBanner: false,
        theme: theme(PaperTheme.day),
        darkTheme: theme(PaperTheme.night),
        // Small text at WCAG AA when the OS asks for more contrast.
        highContrastTheme: theme(
          PaperTheme.dayHighContrast,
          highContrast: true,
        ),
        highContrastDarkTheme: theme(
          PaperTheme.nightHighContrast,
          highContrast: true,
        ),
        themeMode: _session.theme,
        // Reduce Motion: switch themes without the crossfade.
        themeAnimationDuration: eInk || MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : PaperMotion.themeCrossfade,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: eInk || MediaQuery.disableAnimationsOf(context),
          ),
          child: LockScreen(lock: _session.appLock, child: child!),
        ),
        routerConfig: _router,
      );
    },
  );
}
