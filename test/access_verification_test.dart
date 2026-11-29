import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ngmusic/ui/screens/captcha_bypass_screen.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

class _WebView extends WebViewPlatform {
  late _Controller controller;
  late _Delegate delegate;

  @override
  PlatformWebViewController createPlatformWebViewController(
          PlatformWebViewControllerCreationParams params) =>
      controller = _Controller(params);
  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
          PlatformNavigationDelegateCreationParams params) =>
      delegate = _Delegate(params);
  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
          PlatformWebViewWidgetCreationParams params) =>
      _Page(params);
}

class _Controller extends PlatformWebViewController {
  _Controller(super.params) : super.implementation();
  int pageStatus = 0;
  final loads = <Uri>[];
  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async =>
      pageStatus;
  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {}
  @override
  Future<void> setPlatformNavigationDelegate(
      PlatformNavigationDelegate handler) async {}
  @override
  Future<void> loadRequest(LoadRequestParams params) async =>
      loads.add(params.uri);
}

class _Delegate extends PlatformNavigationDelegate {
  _Delegate(super.params) : super.implementation();
  late PageEventCallback start, finish;
  late WebResourceErrorCallback resourceError;
  @override
  Future<void> setOnPageStarted(PageEventCallback callback) async =>
      start = callback;
  @override
  Future<void> setOnPageFinished(PageEventCallback callback) async =>
      finish = callback;
  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback callback) async =>
      resourceError = callback;
  @override
  Future<void> setOnHttpError(HttpResponseErrorCallback callback) async {}
}

class _Page extends PlatformWebViewWidget {
  _Page(super.params) : super.implementation();
  @override
  Widget build(BuildContext context) => const Text('Site in WebView');
}

void main() {
  late _WebView web;
  late List<bool?> results;
  const catalog = '<ul><li data-hub-id="123"><h4>Track</h4></li></ul>';
  setUp(() {
    WebViewPlatform.instance = web = _WebView();
    results = [];
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => TextButton(
                child: const Text('Verify'),
                onPressed: () async {
                  results.add(await Navigator.push<bool>(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const CaptchaBypassScreen())));
                }))));
    await tester.tap(find.text('Verify'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    web.delegate.start(web.controller.loads.single.toString());
  }

  testWidgets('detects completion in place and checks the app once',
      (tester) async {
    await open(tester);
    final requests = <Uri>[];
    http.runWithClient(
        () => web.delegate.finish(web.controller.loads.single.toString()),
        () => MockClient((req) async {
              requests.add(req.url);
              return http.Response(catalog, 200);
            }));
    web.delegate.resourceError(const WebResourceError(
        errorCode: -1, description: 'Missing image', isForMainFrame: false));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Site in WebView'), findsOneWidget);
    expect(requests, isEmpty);
    expect(results, isEmpty);
    web.controller.pageStatus = 1;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(requests, web.controller.loads);
    expect(results, [true]);
  });

  testWidgets('a stale catalog response cannot dismiss a new challenge',
      (tester) async {
    await open(tester);
    final url = web.controller.loads.single.toString();
    final response = Completer<http.Response>();
    web.controller.pageStatus = 1;
    http.runWithClient(() => web.delegate.finish(url),
        () => MockClient((_) => response.future));
    await tester.pump();
    web.controller.pageStatus = 0;
    web.delegate.start(url);
    web.delegate.finish(url);
    response.complete(http.Response(catalog, 200));
    await tester.pump(const Duration(seconds: 1));
    expect(results, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(results, [null]);
  });

  testWidgets('a rate-limited app session is not reported as verified',
      (tester) async {
    await open(tester);
    web.controller.pageStatus = 1;
    http.runWithClient(
        () => web.delegate.finish(web.controller.loads.single.toString()),
        () => MockClient((_) async => http.Response('', 429)));
    await tester.pumpAndSettle();
    expect(results, isEmpty);
    expect(find.textContaining('limiting requests'), findsOneWidget);
    expect(find.text('Site in WebView'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(results, [null]);
  });
}
