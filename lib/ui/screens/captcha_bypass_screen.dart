import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../data/repository/ng_repository.dart';

/// Keeps the site's verification page interactive while the user completes it.
class CaptchaBypassScreen extends StatefulWidget {
  const CaptchaBypassScreen({super.key});

  @override
  State<CaptchaBypassScreen> createState() => _CaptchaBypassScreenState();
}

enum _Phase { loading, waiting, checkingAccess, accessUnavailable, pageError }

class _CaptchaBypassScreenState extends State<CaptchaBypassScreen> {
  static final _catalog =
      Uri.parse('https://www.newgrounds.com/audio/featured');
  static const _rateLimitMessage =
      'Newgrounds is limiting requests. Wait a while before trying again.';

  // Read only the top-level document. A redirect, an empty document or an
  // unfamiliar challenge is not proof that the Audio Portal is accessible.
  static const _pageStatus = r'''
    (() => {
      if (location.origin !== 'https://www.newgrounds.com') return 0;
      if (/^\/audio\/featured\/?$/.test(location.pathname) &&
          document.querySelector('li[data-hub-id], .audio-wrapper a[href*="/audio/listen/"]')) return 1;
      const text = document.body?.innerText || '';
      if (/too many requests|wait a bit before trying again/i.test(text)) return 2;
      if (/^\s*(verification (complete|successful)|access (verified|granted))[.!]?\s*$/im.test(text)) return 1;
      return 0;
    })()
  ''';

  final _ctrl = WebViewController();
  Timer? _nextCheck;
  int _navigation = 0;
  _Phase _phase = _Phase.loading;
  String? _message;

  @override
  void initState() {
    super.initState();
    _openPage();
  }

  Future<void> _openPage() async {
    await _ctrl.setJavaScriptMode(JavaScriptMode.unrestricted);
    await _ctrl.setNavigationDelegate(NavigationDelegate(
      onPageStarted: (_) {
        if (mounted) _beginNavigation();
      },
      onPageFinished: (_) {
        if (!mounted || _phase != _Phase.loading) return;
        setState(() => _phase = _Phase.waiting);
        _inspectPage(_navigation);
      },
      onWebResourceError: (error) {
        if (!mounted || error.isForMainFrame != true) return;
        _showPageError('Failed to load Newgrounds: ${error.description}');
      },
      onHttpError: (error) {
        if (mounted &&
            error.request?.uri == _catalog &&
            error.response?.statusCode == 429) {
          setState(() => _message = _rateLimitMessage);
        }
      },
    ));
    if (mounted) await _loadCatalog();
  }

  void _beginNavigation() {
    _nextCheck?.cancel();
    _navigation++;
    setState(() {
      _phase = _Phase.loading;
      _message = null;
    });
  }

  Future<void> _loadCatalog() async {
    _beginNavigation();
    try {
      await _ctrl.loadRequest(_catalog);
    } catch (_) {
      if (mounted) _showPageError('Could not open Newgrounds.');
    }
  }

  void _showPageError(String message) {
    _nextCheck?.cancel();
    _navigation++;
    setState(() {
      _phase = _Phase.pageError;
      _message = message;
    });
  }

  Future<void> _inspectPage(int navigation) async {
    Object? status;
    try {
      status = await _ctrl.runJavaScriptReturningResult(_pageStatus);
    } catch (_) {
      // A navigation can replace the document during evaluation.
    }
    if (!mounted || navigation != _navigation) return;
    if (status == 1) {
      await _checkAppAccess();
      return;
    }
    if (status == 2 && _message != _rateLimitMessage) {
      setState(() => _message = _rateLimitMessage);
    }
    // The challenge can update the DOM without a second onPageFinished.
    // Re-read the existing document; do not reload it or send HTTP requests.
    _nextCheck =
        Timer(const Duration(seconds: 1), () => _inspectPage(navigation));
  }

  Future<void> _checkAppAccess() async {
    final navigation = _navigation;
    setState(() {
      _phase = _Phase.checkingAccess;
      _message = null;
    });
    String message;
    try {
      // The WebView and the app have different HTTP sessions. Only report
      // success once the ordinary app client can actually read the catalog.
      final tracks = await NgRepository()
          .getFeaturedTracks()
          .timeout(const Duration(seconds: 25));
      if (!mounted || navigation != _navigation) return;
      if (tracks.isNotEmpty) {
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, true);
        }
        return;
      }
      message = 'The page opened, but GroundPipe cannot read the catalog yet.';
    } on NgRateLimitException {
      message = _rateLimitMessage;
    } catch (_) {
      message =
          'GroundPipe could not reach the catalog. Try checking access again.';
    }
    if (!mounted || navigation != _navigation) return;
    setState(() {
      _phase = _Phase.accessUnavailable;
      _message = message;
    });
  }

  @override
  void dispose() {
    _nextCheck?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Verify access'),
        actions: [
          IconButton(
            tooltip: 'Reload page',
            onPressed: _phase == _Phase.checkingAccess ? null : _loadCatalog,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          if (_phase == _Phase.loading || _phase == _Phase.checkingAccess)
            const LinearProgressIndicator(),
          Expanded(child: WebViewWidget(controller: _ctrl)),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(children: [
                Text(_message!, textAlign: TextAlign.center),
                if (_phase == _Phase.accessUnavailable)
                  TextButton(
                    onPressed: _checkAppAccess,
                    child: const Text('Check access again'),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}
