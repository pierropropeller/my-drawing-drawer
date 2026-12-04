import 'package:flutter/foundation.dart';

import '../debug/input_diagnostics.dart';

/// 小紅書讀取的診斷日誌（D-159）：只在 debug 版輸出到 debugPrint 和診斷面板，release 不輸出。
/// 只記步驟、網址路徑和錯誤，不記頁面內容。
void xhsLog(String message) {
  if (!kDebugMode) return;
  debugPrint('[xhs] $message');
  try {
    InputDiagLog.instance.add('xhs', message);
  } catch (_) {
    // 純 Dart 測試沒有 Flutter binding。
  }
}

/// 網址縮短成 host＋path（query 只留參數名，xsec_token 之類不印出來）。
String xhsShortUrl(String url) {
  final u = Uri.tryParse(url);
  if (u == null || u.host.isEmpty) {
    return url.length > 60 ? '${url.substring(0, 60)}…' : url;
  }
  final q = u.queryParameters.keys.join(',');
  return '${u.scheme}://${u.host}${u.path}${q.isEmpty ? '' : '?[$q]'}';
}
