import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'author_link.dart';
import 'xhs_log.dart';

/// 用看不見的 WebView 打開小紅書頁面，讀 `window.__INITIAL_STATE__`（D-159）。
///
/// 小紅書會擋一般 HTTP 抓網頁（TLS 指紋、簽名），但真的瀏覽器打開筆記分享連結可以看到內容；
/// 短連結由 WebView 自己轉址，`xsec_token` 會留著。WebView 掛在 App 自己的畫面最底下
/// （[XhsWebHost]，2×2 px、幾乎全透明、不接觸控），不需要任何特殊權限。
class WebXhsPageReader implements XhsPageReader {
  WebXhsPageReader._();
  static final instance = WebXhsPageReader._();

  /// 目前在讀的頁面；[XhsWebHost] 把它放進畫面樹（iOS／Android 都比較不會被暫停）。
  static final active = ValueNotifier<WebViewController?>(null);

  static const _timeout = Duration(seconds: 20);
  static const _poll = Duration(milliseconds: 600);

  /// 電腦版 Chrome：手機版頁面常常只叫你開 App。
  static const _ua =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36';

  /// 從 `__INITIAL_STATE__` 挑出要的欄位（Vue 的 ref 先拆開），用 channel 傳回來。
  /// 被導到登入／驗證頁就回 `{blocked:true}`。
  static const _js = r'''
(function(){
  try {
    var path = location.pathname || '';
    if (/website-login|\/login|captcha/.test(path)) {
      DrawerXhs.postMessage(JSON.stringify({blocked: true, url: location.href}));
      return;
    }
    var s = window.__INITIAL_STATE__;
    if (!s) {
      DrawerXhs.postMessage(JSON.stringify({probe: true, url: location.href,
        ready: document.readyState, title: (document.title || '').slice(0, 40)}));
      return;
    }
    function v(x) {
      try {
        if (x && typeof x === 'object' && '_rawValue' in x) return x._rawValue;
        if (x && typeof x === 'object' && '__v_isRef' in x) return x._value;
      } catch (e) {}
      return x;
    }
    var out = {url: location.href};
    var found = false;
    function pickUser(u) {
      u = v(u);
      if (!u || !u.userId) return null;
      return {userId: u.userId, nickname: u.nickname || u.nickName, avatar: u.avatar};
    }
    function pickNote(n) {
      n = v(n);
      if (!n) return null;
      var user = pickUser(n.user);
      if (!user) return null;
      var imgs = [];
      var list = v(n.imageList) || [];
      for (var i = 0; i < list.length; i++) {
        var im = v(list[i]) || {};
        imgs.push({urlDefault: im.urlDefault || im.url || '', urlPre: im.urlPre || ''});
      }
      return {user: user, title: n.title || '', desc: n.desc || '', imageList: imgs};
    }
    var note = v(s.note);
    var map = note && v(note.noteDetailMap);
    if (map) {
      var keys = Object.keys(map), dm = {};
      for (var k = 0; k < keys.length; k++) {
        var e = v(map[keys[k]]);
        var n = e && pickNote(e.note);
        if (n) { dm[keys[k]] = {note: n}; found = true; }
      }
      if (found) out.note = {noteDetailMap: dm};
    }
    var nd = v(s.noteData);
    var d = nd && v(nd.data);
    var pn = d && pickNote(d.noteData);
    if (pn) { out.noteData = {data: {noteData: pn}}; found = true; }
    var user = v(s.user);
    var page = user && v(user.userPageData);
    var info = page && v(page.basicInfo);
    if (info && info.nickname) {
      out.user = {userPageData: {basicInfo: {
        nickname: info.nickname, redId: info.redId,
        imageb: info.imageb, images: info.images}}};
      found = true;
    }
    if (found) DrawerXhs.postMessage(JSON.stringify(out));
    else DrawerXhs.postMessage(JSON.stringify({probe: true, url: location.href,
      ready: document.readyState, keys: Object.keys(s).join(',').slice(0, 120)}));
  } catch (e) {
    try { DrawerXhs.postMessage(JSON.stringify({probe: true, error: String(e).slice(0, 120)})); } catch (e2) {}
  }
})();
''';

  Future<void> _tail = Future.value();

  /// 一次只開一頁（畫面上只有一個位置）。
  @override
  Future<Map<String, dynamic>> read(Uri url) {
    final r = _tail.then((_) => _read(url));
    _tail = r.then((_) {}, onError: (_) {});
    return r;
  }

  Future<Map<String, dynamic>> _read(Uri url) async {
    final done = Completer<Map<String, dynamic>>();
    final watch = Stopwatch()..start();
    void log(String m) => xhsLog('web ${watch.elapsedMilliseconds}ms $m');
    log('open ${xhsShortUrl(url.toString())}');
    late final WebViewController c;
    try {
      c = WebViewController();
    } catch (e) {
      log('create failed: $e');
      throw AuthorLinkException('web create ${e.runtimeType}');
    }
    Timer? timer;
    var lastProbe = '';
    var polls = 0;
    void poll() {
      if (done.isCompleted) return;
      polls++;
      c.runJavaScript(_js).catchError((Object e) {
        if (polls <= 2) log('js error: $e');
      });
    }

    try {
      await c.setJavaScriptMode(JavaScriptMode.unrestricted);
      await c.setUserAgent(_ua);
      await c.addJavaScriptChannel(
        'DrawerXhs',
        onMessageReceived: (m) {
          if (done.isCompleted) return;
          try {
            final j = jsonDecode(m.message);
            if (j is! Map<String, dynamic>) return;
            if (j['probe'] == true) {
              final u = '${j['url'] ?? ''}';
              final p =
                  '${xhsShortUrl(u)} ready=${j['ready'] ?? ''} '
                  '${j.containsKey('keys') ? 'state keys=${j['keys']}' : 'no state'}'
                  '${j['title'] != null ? ' title="${j['title']}"' : ''}'
                  '${j['error'] != null ? ' error=${j['error']}' : ''}';
              if (p != lastProbe) log('probe $p');
              lastProbe = p;
              return;
            }
            if (j['blocked'] == true) {
              log('blocked at ${xhsShortUrl('${j['url'] ?? ''}')}');
              done.completeError(const AuthorLinkException('web blocked'));
            } else {
              done.complete(j);
            }
          } catch (_) {}
        },
      );
      await c.setNavigationDelegate(
        NavigationDelegate(
          // 頁面想跳去開 App（xhsdiscover:// 之類）就擋掉，留在網頁。
          onNavigationRequest: (r) {
            final ok = r.url.startsWith('http');
            log('${ok ? 'nav' : 'blocked nav'} ${xhsShortUrl(r.url)}');
            return ok
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onPageStarted: (u) => log('page start ${xhsShortUrl(u)}'),
          onPageFinished: (u) {
            log('page done ${xhsShortUrl(u)}');
            poll();
          },
          onHttpError: (e) => log(
            'http ${e.response?.statusCode} ${xhsShortUrl('${e.request?.uri ?? ''}')}',
          ),
          onWebResourceError: (e) => log(
            'load error ${e.errorCode} ${e.description} '
            '${xhsShortUrl(e.url ?? '')} main=${e.isForMainFrame}',
          ),
        ),
      );
      active.value = c;
      await c.loadRequest(
        url,
        headers: const {'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8'},
      );
      timer = Timer.periodic(_poll, (_) => poll());
      final r = await done.future.timeout(_timeout);
      log('got state');
      return r;
    } on AuthorLinkException {
      rethrow;
    } on TimeoutException {
      log('timeout after $polls polls');
      throw const AuthorLinkException('web timeout');
    } catch (e) {
      log('error: $e');
      throw AuthorLinkException('web ${e.runtimeType}');
    } finally {
      timer?.cancel();
      if (identical(active.value, c)) active.value = null;
      // 停掉頁面上還在跑的東西（影片、計時器）。
      unawaited(c.loadRequest(Uri.parse('about:blank')).catchError((_) {}));
    }
  }
}

/// 放在 App 最外層：正在讀小紅書時，把 WebView 疊在畫面左上角 2×2 px、幾乎全透明、
/// 不接觸控。看不到、也點不到。
class XhsWebHost extends StatelessWidget {
  const XhsWebHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    textDirection: TextDirection.ltr,
    children: [
      child,
      ValueListenableBuilder<WebViewController?>(
        valueListenable: WebXhsPageReader.active,
        builder: (context, c, _) => c == null
            ? const SizedBox.shrink()
            : Positioned(
                left: 0,
                top: 0,
                width: 2,
                height: 2,
                child: IgnorePointer(
                  child: Opacity(
                    opacity: 0.01,
                    child: WebViewWidget(controller: c),
                  ),
                ),
              ),
      ),
    ],
  );
}
