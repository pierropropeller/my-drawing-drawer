import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huakeng/data/author_link.dart';

const _uid = '5f1234567890abcdef123456';
const _nid = '6a0000000000000000000001';

String _page(Map<String, dynamic> state) =>
    '<html><script>window.__INITIAL_STATE__='
    '${jsonEncode(state).replaceAll('"__U__"', 'undefined')}</script></html>';

/// 小紅書：App 分享的筆記短連結 → 轉址到筆記 → 讀作者（D-156 補）。
void main() {
  test('解析：xhslink.cn 個人頁短連結', () {
    expect(
      parseLinkInput(LinkPlatform.xhs, 'https://xhslink.cn/m/59yeNAHiSqJ'),
      'https://xhslink.cn/m/59yeNAHiSqJ',
    );
  });

  test('解析：短連結、筆記網址、整段分享文字', () {
    expect(
      parseLinkInput(LinkPlatform.xhs, 'http://xhslink.com/o/FsNEcTUT8D'),
      'http://xhslink.com/o/FsNEcTUT8D',
    );
    expect(
      parseLinkInput(
        LinkPlatform.xhs,
        '88 便裝汀發布了一篇小紅書筆記，快來看吧！ 😆 xhslink.com/a/AbC123，複製本條信息',
      ),
      'https://xhslink.com/a/AbC123',
    );
    expect(
      parseLinkInput(
        LinkPlatform.xhs,
        'https://www.xiaohongshu.com/discovery/item/$_nid?xsec_token=x',
      ),
      'https://www.xiaohongshu.com/discovery/item/$_nid?xsec_token=x',
    );
  });

  final note = _page({
    'note': {
      'noteDetailMap': {
        _nid: {
          'note': {
            'user': {
              'userId': _uid,
              'nickname': '便裝汀',
              'avatar': 'https://a/1.jpg',
            },
            'x': '__U__',
          },
        },
      },
    },
  });

  MockClient client({required bool profileOk}) => MockClient((r) async {
    if (r.url.host == 'xhslink.com') {
      return http.Response(
        '',
        302,
        headers: {
          'location':
              'https://www.xiaohongshu.com/discovery/item/$_nid?xsec_token=t',
        },
      );
    }
    if (r.url.path.startsWith('/discovery/item/')) {
      return http.Response.bytes(utf8.encode(note), 200);
    }
    if (r.url.path == '/user/profile/$_uid') {
      if (!profileOk) return http.Response('', 302);
      return http.Response.bytes(
        utf8.encode(
          _page({
            'user': {
              'userPageData': {
                'basicInfo': {
                  'nickname': '便裝汀',
                  'redId': '95270001',
                  'imageb': 'https://a/b.jpg',
                },
              },
            },
          }),
        ),
        200,
      );
    }
    return http.Response('', 404);
  });

  test('短連結 → 筆記 → 個人頁：拿到小紅書號、大頭像', () async {
    final p = await HttpAuthorLinkService(client(profileOk: true))
        .lookup(LinkPlatform.xhs, 'http://xhslink.com/o/FsNEcTUT8D');
    expect(p.userId, _uid);
    expect(p.name, '便裝汀');
    expect(p.handle, '95270001');
    expect(p.avatarUrl, 'https://a/b.jpg');
  });

  test('手機版頁面（noteData）＋ new Map([])、undefined 也讀得到', () async {
    final html =
        '<script>window.__INITIAL_STATE__={"global":new Map([]),"x":undefined,'
        '"noteData":{"data":{"noteData":{"user":{"userId":"$_uid",'
        '"nickName":"便裝汀","avatar":"https://a/2.jpg"}}}}}</script>';
    final c = MockClient((r) async {
      if (r.url.path.startsWith('/explore/')) {
        expect(r.headers['User-Agent'], contains('Windows'));
        return http.Response.bytes(utf8.encode(html), 200);
      }
      return http.Response('', 404);
    });
    final p = await HttpAuthorLinkService(c).lookup(
      LinkPlatform.xhs,
      'https://www.xiaohongshu.com/explore/$_nid?xsec_token=t',
    );
    expect(p.name, '便裝汀');
    expect(p.avatarUrl, 'https://a/2.jpg');
  });

  test('個人頁被擋：用筆記上的作者資料', () async {
    final p = await HttpAuthorLinkService(client(profileOk: false))
        .lookup(LinkPlatform.xhs, 'http://xhslink.com/o/FsNEcTUT8D');
    expect(p.userId, _uid);
    expect(p.name, '便裝汀');
    expect(p.avatarUrl, 'https://a/1.jpg');
  });

  group('D-159 看不見的 WebView', () {
    final noHttp = MockClient((r) async => http.Response('', 403));
    final noteState = {
      'url': 'https://www.xiaohongshu.com/discovery/item/$_nid?xsec_token=t',
      'note': {
        'noteDetailMap': {
          _nid: {
            'note': {
              'user': {
                'userId': _uid,
                'nickname': '便裝汀',
                'avatar': 'https://a/1.jpg',
              },
            },
          },
        },
      },
    };
    final profileState = {
      'url': 'https://www.xiaohongshu.com/user/profile/$_uid',
      'user': {
        'userPageData': {
          'basicInfo': {
            'nickname': '便裝汀',
            'redId': '95270001',
            'imageb': 'https://a/b.jpg',
          },
        },
      },
    };

    test('短連結交給 WebView 轉址 → 筆記 → 個人頁', () async {
      final seen = <String>[];
      final web = _FakeReader((u) async {
        seen.add(u.toString());
        if (u.host == 'xhslink.com') return noteState;
        if (u.host == 'xhslink.cn') return profileState;
        if (u.path == '/user/profile/$_uid') return profileState;
        throw const AuthorLinkException('404');
      });
      final p = await HttpAuthorLinkService(
        noHttp,
        web,
      ).lookup(LinkPlatform.xhs, 'http://xhslink.com/o/7bKZvsnjOya');
      expect(seen.first, 'https://xhslink.com/o/7bKZvsnjOya');
      expect(p.userId, _uid);
      expect(p.handle, '95270001');
      expect(p.avatarUrl, 'https://a/b.jpg');
    });

    test('xhslink.cn 個人頁短連結 → 轉址後的個人頁', () async {
      final web = _FakeReader(
        (u) async => {
          ...profileState,
          'url': 'https://www.xiaohongshu.com/user/profile/$_uid?xsec_token=t',
        },
      );
      final p = await HttpAuthorLinkService(noHttp, web).lookup(
        LinkPlatform.xhs,
        parseLinkInput(LinkPlatform.xhs, 'https://xhslink.cn/m/59yeNAHiSqJ')!,
      );
      expect(p.userId, _uid);
      expect(p.handle, '95270001');
    });

    test('個人頁讀不到：用筆記上的作者', () async {
      final web = _FakeReader((u) async {
        if (u.host == 'xhslink.com') return noteState;
        throw const AuthorLinkException('blocked');
      });
      final p = await HttpAuthorLinkService(
        noHttp,
        web,
      ).lookup(LinkPlatform.xhs, 'http://xhslink.com/o/7bKZvsnjOya');
      expect(p.userId, _uid);
      expect(p.name, '便裝汀');
      expect(p.avatarUrl, 'https://a/1.jpg');
    });

    test('用 id 更新：讀個人頁', () async {
      final web = _FakeReader((u) async => profileState);
      final p = await HttpAuthorLinkService(
        noHttp,
        web,
      ).refresh(LinkPlatform.xhs, userId: _uid);
      expect(p.handle, '95270001');
    });

    test('WebView 讀不到：改用直接抓網頁', () async {
      final web = _FakeReader(
        (u) async => throw const AuthorLinkException('web timeout'),
      );
      final p = await HttpAuthorLinkService(
        client(profileOk: true),
        web,
      ).lookup(LinkPlatform.xhs, 'http://xhslink.com/o/FsNEcTUT8D');
      expect(p.handle, '95270001');
    });

    test('兩種都讀不到：一般失敗', () async {
      final web = _FakeReader(
        (u) async => throw const AuthorLinkException('web timeout'),
      );
      expect(
        HttpAuthorLinkService(
          noHttp,
          web,
        ).lookup(LinkPlatform.xhs, 'http://xhslink.com/o/7bKZvsnjOya'),
        throwsA(isA<AuthorLinkException>()),
      );
    });
  });
}

class _FakeReader implements XhsPageReader {
  _FakeReader(this.f);
  final Future<Map<String, dynamic>> Function(Uri) f;
  @override
  Future<Map<String, dynamic>> read(Uri url) => f(url);
}
