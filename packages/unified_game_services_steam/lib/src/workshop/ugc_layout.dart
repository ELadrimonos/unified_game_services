import 'dart:convert';
import 'dart:typed_data';

/// Struct packing used by the Steamworks headers on a platform.
///
/// `isteamugc.h` wraps its structs in `pack(4)` or `pack(8)` depending on the
/// platform, but the `steamworks` bindings are generated as `@Packed(8)`
/// (the Windows layout). Reading UGC structs through those bindings returns
/// garbage on Linux, so every UGC struct is decoded here by offset instead.
///
/// Verified on Linux x64 (`pack4`) against appId 480; Windows is `pack8`.
/// macOS is assumed to match Linux **[unverified]**.
enum UgcPack {
  /// `pack(4)`: Linux (verified) and macOS (unverified).
  pack4(4),

  /// `pack(8)`: Windows.
  pack8(8);

  const UgcPack(this.alignment);

  /// Maximum member alignment under this packing.
  final int alignment;

  /// The packing for the running platform, given `Platform.isWindows`.
  static UgcPack forPlatform({required bool isWindows}) =>
      isWindows ? pack8 : pack4;
}

/// Lays out struct members under a [UgcPack], like a C compiler would.
class _Layout {
  _Layout(this.pack);

  final UgcPack pack;
  int _offset = 0;

  /// Returns the offset of a member of [size] bytes and natural [align].
  int field(int size, [int? align]) {
    final a = (align ?? size).clamp(1, pack.alignment);
    _offset = (_offset + a - 1) ~/ a * a;
    final at = _offset;
    _offset += size;
    return at;
  }

  /// Total struct size, padded to the largest member alignment under pack.
  int size(int structAlign) {
    final a = structAlign.clamp(1, pack.alignment);
    return (_offset + a - 1) ~/ a * a;
  }
}

/// Offsets and size of `SteamUGCDetails_t` under a given packing.
class UgcDetailsLayout {
  /// Computes the layout for [pack].
  factory UgcDetailsLayout(UgcPack pack) {
    final l = _Layout(pack);
    final publishedFileId = l.field(8);
    final result = l.field(4);
    final fileType = l.field(4);
    final creatorAppId = l.field(4);
    final consumerAppId = l.field(4);
    final title = l.field(129, 1);
    final description = l.field(8000, 1);
    final steamIdOwner = l.field(8);
    final timeCreated = l.field(4);
    final timeUpdated = l.field(4);
    final timeAddedToUserList = l.field(4);
    final visibility = l.field(4);
    final banned = l.field(1);
    final acceptedForUse = l.field(1);
    final tagsTruncated = l.field(1);
    final tags = l.field(1025, 1);
    final file = l.field(8);
    final previewFile = l.field(8);
    final fileName = l.field(260, 1);
    final fileSize = l.field(4);
    final previewFileSize = l.field(4);
    final url = l.field(256, 1);
    final votesUp = l.field(4);
    final votesDown = l.field(4);
    final score = l.field(4);
    final numChildren = l.field(4);
    final totalFilesSize = l.field(8);
    return UgcDetailsLayout._(
      pack,
      l.size(8),
      publishedFileId,
      result,
      fileType,
      creatorAppId,
      consumerAppId,
      title,
      description,
      steamIdOwner,
      timeCreated,
      timeUpdated,
      timeAddedToUserList,
      visibility,
      banned,
      acceptedForUse,
      tagsTruncated,
      tags,
      file,
      previewFile,
      fileName,
      fileSize,
      previewFileSize,
      url,
      votesUp,
      votesDown,
      score,
      numChildren,
      totalFilesSize,
    );
  }

  const UgcDetailsLayout._(
    this.pack,
    this.size,
    this.publishedFileId,
    this.result,
    this.fileType,
    this.creatorAppId,
    this.consumerAppId,
    this.title,
    this.description,
    this.steamIdOwner,
    this.timeCreated,
    this.timeUpdated,
    this.timeAddedToUserList,
    this.visibility,
    this.banned,
    this.acceptedForUse,
    this.tagsTruncated,
    this.tags,
    this.file,
    this.previewFile,
    this.fileName,
    this.fileSize,
    this.previewFileSize,
    this.url,
    this.votesUp,
    this.votesDown,
    this.score,
    this.numChildren,
    this.totalFilesSize,
  );

  /// The packing this layout was computed for.
  final UgcPack pack;

  /// `sizeof(SteamUGCDetails_t)`: allocate at least this many bytes.
  final int size;

  // Member offsets, in declaration order.
  final int publishedFileId;
  final int result;
  final int fileType;
  final int creatorAppId;
  final int consumerAppId;
  final int title;
  final int description;
  final int steamIdOwner;
  final int timeCreated;
  final int timeUpdated;
  final int timeAddedToUserList;
  final int visibility;
  final int banned;
  final int acceptedForUse;
  final int tagsTruncated;
  final int tags;
  final int file;
  final int previewFile;
  final int fileName;
  final int fileSize;
  final int previewFileSize;
  final int url;
  final int votesUp;
  final int votesDown;
  final int score;
  final int numChildren;
  final int totalFilesSize;
}

/// Decoded `SteamUGCDetails_t` (raw wire values; mapping to public models
/// happens elsewhere).
class UgcDetails {
  const UgcDetails({
    required this.publishedFileId,
    required this.result,
    required this.fileType,
    required this.creatorAppId,
    required this.consumerAppId,
    required this.title,
    required this.description,
    required this.steamIdOwner,
    required this.timeCreated,
    required this.timeUpdated,
    required this.timeAddedToUserList,
    required this.visibility,
    required this.banned,
    required this.acceptedForUse,
    required this.tagsTruncated,
    required this.tags,
    required this.fileName,
    required this.fileSize,
    required this.previewFileSize,
    required this.url,
    required this.votesUp,
    required this.votesDown,
    required this.score,
    required this.numChildren,
    required this.totalFilesSize,
  });

  final int publishedFileId;
  final int result;
  final int fileType;
  final int creatorAppId;
  final int consumerAppId;
  final String title;
  final String description;
  final int steamIdOwner;
  final int timeCreated;
  final int timeUpdated;
  final int timeAddedToUserList;
  final int visibility;
  final bool banned;
  final bool acceptedForUse;
  final bool tagsTruncated;

  /// Comma-separated tag list as Steam returns it.
  final String tags;
  final String fileName;
  final int fileSize;
  final int previewFileSize;
  final String url;
  final int votesUp;
  final int votesDown;
  final double score;
  final int numChildren;
  final int totalFilesSize;
}

String _cString(Uint8List bytes, int offset, int maxLen) {
  var end = offset;
  final limit = offset + maxLen;
  while (end < limit && bytes[end] != 0) {
    end++;
  }
  return const Utf8Decoder(allowMalformed: true).convert(bytes, offset, end);
}

/// Decodes one `SteamUGCDetails_t` from [bytes] under [layout].
///
/// [bytes] must hold at least [UgcDetailsLayout.size] bytes.
UgcDetails decodeUgcDetails(Uint8List bytes, UgcDetailsLayout layout) {
  if (bytes.length < layout.size) {
    throw ArgumentError.value(
      bytes.length,
      'bytes.length',
      'SteamUGCDetails_t needs ${layout.size} bytes',
    );
  }
  final d = ByteData.sublistView(bytes);
  const e = Endian.little;
  return UgcDetails(
    publishedFileId: d.getUint64(layout.publishedFileId, e),
    result: d.getInt32(layout.result, e),
    fileType: d.getInt32(layout.fileType, e),
    creatorAppId: d.getUint32(layout.creatorAppId, e),
    consumerAppId: d.getUint32(layout.consumerAppId, e),
    title: _cString(bytes, layout.title, 129),
    description: _cString(bytes, layout.description, 8000),
    steamIdOwner: d.getUint64(layout.steamIdOwner, e),
    timeCreated: d.getUint32(layout.timeCreated, e),
    timeUpdated: d.getUint32(layout.timeUpdated, e),
    timeAddedToUserList: d.getUint32(layout.timeAddedToUserList, e),
    visibility: d.getInt32(layout.visibility, e),
    banned: d.getUint8(layout.banned) != 0,
    acceptedForUse: d.getUint8(layout.acceptedForUse) != 0,
    tagsTruncated: d.getUint8(layout.tagsTruncated) != 0,
    tags: _cString(bytes, layout.tags, 1025),
    fileName: _cString(bytes, layout.fileName, 260),
    fileSize: d.getInt32(layout.fileSize, e),
    previewFileSize: d.getInt32(layout.previewFileSize, e),
    url: _cString(bytes, layout.url, 256),
    votesUp: d.getUint32(layout.votesUp, e),
    votesDown: d.getUint32(layout.votesDown, e),
    score: d.getFloat32(layout.score, e),
    numChildren: d.getUint32(layout.numChildren, e),
    totalFilesSize: d.getUint64(layout.totalFilesSize, e),
  );
}

/// `DownloadItemResult_t` (callback 3406): `AppId_t`, `PublishedFileId_t`, `EResult`.
({int appId, int publishedFileId, int result}) decodeDownloadItemResult(
  Uint8List bytes,
  UgcPack pack,
) {
  final l = _Layout(pack);
  final app = l.field(4);
  final id = l.field(8);
  final res = l.field(4);
  _need(bytes, l.size(8), 'DownloadItemResult_t');
  final d = ByteData.sublistView(bytes);
  return (
    appId: d.getUint32(app, Endian.little),
    publishedFileId: d.getUint64(id, Endian.little),
    result: d.getInt32(res, Endian.little),
  );
}

/// `ItemInstalled_t` (callback 3405): app, file id, legacy content handle,
/// manifest id.
({int appId, int publishedFileId, int manifestId}) decodeItemInstalled(
  Uint8List bytes,
  UgcPack pack,
) {
  final l = _Layout(pack);
  final app = l.field(4);
  final id = l.field(8);
  l.field(8); // UGCHandle_t m_hLegacyContent
  final manifest = l.field(8);
  _need(bytes, l.size(8), 'ItemInstalled_t');
  final d = ByteData.sublistView(bytes);
  return (
    appId: d.getUint32(app, Endian.little),
    publishedFileId: d.getUint64(id, Endian.little),
    manifestId: d.getUint64(manifest, Endian.little),
  );
}

/// `RemoteStorageSubscribePublishedFileResult_t` (1313) and the unsubscribe
/// variant (1315): `EResult`, `PublishedFileId_t`.
({int result, int publishedFileId}) decodeSubscribeResult(
  Uint8List bytes,
  UgcPack pack,
) {
  final l = _Layout(pack);
  final res = l.field(4);
  final id = l.field(8);
  _need(bytes, l.size(8), 'RemoteStorage(Un)SubscribePublishedFileResult_t');
  final d = ByteData.sublistView(bytes);
  return (
    result: d.getInt32(res, Endian.little),
    publishedFileId: d.getUint64(id, Endian.little),
  );
}

/// `SteamUGCQueryCompleted_t` (3401). Same bytes under both packings.
({
  int handle,
  int result,
  int numResults,
  int totalMatching,
  bool cached,
  String nextCursor,
})
decodeQueryCompleted(Uint8List bytes) {
  _need(bytes, 277, 'SteamUGCQueryCompleted_t');
  final d = ByteData.sublistView(bytes);
  return (
    handle: d.getUint64(0, Endian.little),
    result: d.getInt32(8, Endian.little),
    numResults: d.getUint32(12, Endian.little),
    totalMatching: d.getUint32(16, Endian.little),
    cached: d.getUint8(20) != 0,
    nextCursor: _cString(bytes, 21, 256),
  );
}

void _need(Uint8List bytes, int size, String name) {
  if (bytes.length < size) {
    throw ArgumentError.value(
      bytes.length,
      'bytes.length',
      '$name needs at least $size bytes',
    );
  }
}

/// A scalar member of a callback struct, for [UgcStructShape].
typedef UgcField = ({int size, int align});

/// A 1-byte member (`bool`).
const UgcField ugcBool = (size: 1, align: 1);

/// A 4-byte member (`EResult`, `AppId_t`, `uint32`).
const UgcField ugcU32 = (size: 4, align: 4);

/// An 8-byte member (`PublishedFileId_t`, `uint64`).
const UgcField ugcU64 = (size: 8, align: 8);

/// An opaque byte array of [size] bytes (alignment 1).
UgcField ugcBytes(int size) => (size: size, align: 1);

/// The layout of a callback / call-result struct under a [UgcPack], for
/// structs the `steamworks` bindings get wrong on pack(4) platforms.
///
/// Build it from the members in header order, then [read] a member by index:
///
/// ```dart
/// // CreateItemResult_t { EResult; PublishedFileId_t; bool }
/// final shape = UgcStructShape(pack, [ugcU32, ugcU64, ugcBool]);
/// final id = shape.read(bytes, 1);
/// ```
class UgcStructShape {
  /// Lays out [fields] under [pack].
  factory UgcStructShape(UgcPack pack, List<UgcField> fields) {
    final l = _Layout(pack);
    var maxAlign = 1;
    final offsets = <int>[];
    for (final f in fields) {
      offsets.add(l.field(f.size, f.align));
      if (f.align > maxAlign) maxAlign = f.align;
    }
    return UgcStructShape._(fields, offsets, l.size(maxAlign));
  }

  const UgcStructShape._(this._fields, this._offsets, this.size);

  final List<UgcField> _fields;
  final List<int> _offsets;

  /// `sizeof` the struct under the pack: the exact size Steam reports.
  final int size;

  /// Offset of member [index].
  int offset(int index) => _offsets[index];

  /// Reads scalar member [index] as an unsigned little-endian integer
  /// (1, 4 or 8 bytes).
  int read(Uint8List bytes, int index) {
    if (bytes.length < size) {
      throw ArgumentError.value(
        bytes.length,
        'bytes.length',
        'struct needs $size bytes',
      );
    }
    final d = ByteData.sublistView(bytes);
    final at = _offsets[index];
    return switch (_fields[index].size) {
      1 => d.getUint8(at),
      4 => d.getUint32(at, Endian.little),
      8 => d.getUint64(at, Endian.little),
      final n => throw StateError('Not a scalar member: $n bytes'),
    };
  }
}
