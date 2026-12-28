import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:unified_game_services_steam/src/workshop/ugc_layout.dart';

Uint8List _hex(String s) => Uint8List.fromList(
  s.split(' ').map((b) => int.parse(b, radix: 16)).toList(),
);

void main() {
  group('UgcDetailsLayout', () {
    test('sizes match the values Steam reports on Linux and Windows', () {
      // Linux (pack 4) measured against appId 480; Windows (pack 8) is the
      // generated steamworks sizeOf.
      expect(UgcDetailsLayout(UgcPack.pack4).size, 9772);
      expect(UgcDetailsLayout(UgcPack.pack8).size, 9784);
    });

    test(
      'offsets match the probe (steamIdOwner, fileSize, totalFilesSize)',
      () {
        final p4 = UgcDetailsLayout(UgcPack.pack4);
        expect(p4.steamIdOwner, 8156);
        expect(p4.fileSize, 9484);
        expect(p4.totalFilesSize, 9764);
        final p8 = UgcDetailsLayout(UgcPack.pack8);
        expect(p8.steamIdOwner, 8160);
        expect(p8.fileSize, 9492);
        expect(p8.totalFilesSize, 9776);
      },
    );

    for (final pack in UgcPack.values) {
      test('decodes a synthetic struct under $pack', () {
        final l = UgcDetailsLayout(pack);
        final bytes = Uint8List(l.size);
        final d = ByteData.sublistView(bytes);
        d.setUint64(l.publishedFileId, 3825624014, Endian.little);
        d.setInt32(l.result, 1, Endian.little);
        d.setUint32(l.consumerAppId, 480, Endian.little);
        bytes.setAll(l.title, 'Mi mod'.codeUnits);
        bytes.setAll(l.tags, 'a,b'.codeUnits);
        d.setUint64(l.steamIdOwner, 76561198425984844, Endian.little);
        d.setUint8(l.banned, 1);
        d.setInt32(l.fileSize, 762105, Endian.little);
        d.setUint32(l.votesUp, 7, Endian.little);
        d.setFloat32(l.score, 0.5, Endian.little);
        d.setUint64(l.totalFilesSize, 1 << 40, Endian.little);

        final u = decodeUgcDetails(bytes, l);
        expect(u.publishedFileId, 3825624014);
        expect(u.result, 1);
        expect(u.consumerAppId, 480);
        expect(u.title, 'Mi mod');
        expect(u.tags, 'a,b');
        expect(u.steamIdOwner, 76561198425984844);
        expect(u.banned, isTrue);
        expect(u.acceptedForUse, isFalse);
        expect(u.fileSize, 762105);
        expect(u.votesUp, 7);
        expect(u.score, 0.5);
        expect(u.totalFilesSize, 1 << 40);
      });
    }

    test('rejects a buffer that is too small', () {
      expect(
        () => decodeUgcDetails(Uint8List(100), UgcDetailsLayout(UgcPack.pack4)),
        throwsArgumentError,
      );
    });
  });

  group('callbacks, bytes captured from Steam on Linux (appId 480)', () {
    test('DownloadItemResult_t is 16 bytes under pack 4', () {
      final r = decodeDownloadItemResult(
        _hex('e0 01 00 00 ce 63 06 e4 00 00 00 00 01 00 00 00'),
        UgcPack.pack4,
      );
      expect(r.appId, 480);
      expect(r.publishedFileId, 3825624014);
      expect(r.result, 1);
    });

    test('DownloadItemResult_t under pack 8 uses the 24-byte layout', () {
      final bytes = Uint8List(24);
      final d = ByteData.sublistView(bytes)
        ..setUint32(0, 480, Endian.little)
        ..setUint64(8, 42, Endian.little)
        ..setInt32(16, 1, Endian.little);
      expect(d.lengthInBytes, 24);
      final r = decodeDownloadItemResult(bytes, UgcPack.pack8);
      expect((r.appId, r.publishedFileId, r.result), (480, 42, 1));
    });

    test('ItemInstalled_t', () {
      final r = decodeItemInstalled(
        _hex(
          'e0 01 00 00 ce 63 06 e4 00 00 00 00 ff ff ff ff ff ff ff ff '
          '77 a4 a7 e8 00 00 00 00',
        ),
        UgcPack.pack4,
      );
      expect(r.appId, 480);
      expect(r.publishedFileId, 3825624014);
      expect(r.manifestId, 0xe8a7a477);
    });

    test('(Un)SubscribePublishedFileResult_t', () {
      final r = decodeSubscribeResult(
        _hex('01 00 00 00 ce 63 06 e4 00 00 00 00'),
        UgcPack.pack4,
      );
      expect((r.result, r.publishedFileId), (1, 3825624014));
    });

    test('SteamUGCQueryCompleted_t', () {
      final bytes = Uint8List(280)
        ..setAll(
          0,
          _hex(
            '03 00 00 00 00 00 00 00 01 00 00 00 32 00 00 00 13 19 00 00 01',
          ),
        );
      final q = decodeQueryCompleted(bytes);
      expect(q.handle, 3);
      expect(q.result, 1);
      expect(q.numResults, 50);
      expect(q.totalMatching, 6419);
      expect(q.cached, isTrue);
      expect(q.nextCursor, isEmpty);
    });
  });

  test('UgcPack.forPlatform', () {
    expect(UgcPack.forPlatform(isWindows: true), UgcPack.pack8);
    expect(UgcPack.forPlatform(isWindows: false), UgcPack.pack4);
  });
}
