import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

// Public Steam Workshop (`ISteamUGC`) types. Steam-specific extras: they are
// not part of the unified interface. Pure Dart, safe to import on web.

/// A Workshop item id (`PublishedFileId_t`, an unsigned 64-bit number).
///
/// Ids above 2^63 do not fit a signed Dart `int` on every platform; real
/// Workshop ids are far below that, so this wraps a plain [int].
extension type const WorkshopItemId(int value) {
  /// Parses a decimal id such as the one in a Workshop page URL.
  ///
  /// Throws [FormatException] when [source] is not a positive integer.
  factory WorkshopItemId.parse(String source) {
    final v = int.tryParse(source);
    if (v == null || v <= 0) {
      throw FormatException('Not a Workshop item id', source);
    }
    return WorkshopItemId(v);
  }

  /// The Steam Community page of this item.
  Uri get communityUri => Uri.parse(
    'https://steamcommunity.com/sharedfiles/filedetails/?id=$value',
  );
}

/// Local state of an item (`EItemState` flags).
class WorkshopItemState {
  /// Wraps raw `EItemState` [flags].
  const WorkshopItemState(this.flags);

  /// The raw bit field.
  final int flags;

  /// Steam does not track the item on this client.
  bool get isNone => flags == 0;

  /// The user is subscribed (not just cached).
  bool get isSubscribed => flags & 1 != 0;

  /// The item was created with the legacy `ISteamRemoteStorage`.
  bool get isLegacy => flags & 2 != 0;

  /// The item is installed and usable, maybe out of date.
  bool get isInstalled => flags & 4 != 0;

  /// The item needs an update (not installed yet, or the author updated it).
  bool get needsUpdate => flags & 8 != 0;

  /// An update is downloading right now.
  bool get isDownloading => flags & 16 != 0;

  /// A download was requested and has not started yet.
  bool get isDownloadPending => flags & 32 != 0;

  /// The item is disabled locally and not considered subscribed.
  bool get isDisabledLocally => flags & 64 != 0;

  /// Installed and not waiting on any transfer: safe to read from disk.
  bool get isReadyToUse => isInstalled && !isDownloading && !isDownloadPending;

  @override
  bool operator ==(Object other) =>
      other is WorkshopItemState && other.flags == flags;

  @override
  int get hashCode => flags.hashCode;

  @override
  String toString() => 'WorkshopItemState($flags)';
}

/// Where an installed item lives on disk.
class WorkshopInstallInfo {
  /// Creates install info.
  const WorkshopInstallInfo({
    required this.folder,
    required this.sizeOnDisk,
    required this.updatedAt,
  });

  /// Absolute folder with the item's content.
  final String folder;

  /// Size of the content in bytes.
  final int sizeOnDisk;

  /// When the installed content was last updated.
  final DateTime updatedAt;

  @override
  bool operator ==(Object other) =>
      other is WorkshopInstallInfo &&
      other.folder == folder &&
      other.sizeOnDisk == sizeOnDisk &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(folder, sizeOnDisk, updatedAt);

  @override
  String toString() =>
      'WorkshopInstallInfo($folder, $sizeOnDisk bytes, $updatedAt)';
}

/// Progress of a download in flight.
class WorkshopDownloadProgress {
  /// Creates a progress snapshot.
  const WorkshopDownloadProgress({
    required this.bytesDownloaded,
    required this.bytesTotal,
    required this.state,
  });

  /// Bytes received so far.
  final int bytesDownloaded;

  /// Total bytes, `0` while Steam does not know yet.
  final int bytesTotal;

  /// Item state at the time of the snapshot.
  final WorkshopItemState state;

  /// Fraction in `0..1`, or `null` while the total is unknown.
  double? get fraction =>
      bytesTotal > 0 ? (bytesDownloaded / bytesTotal).clamp(0.0, 1.0) : null;

  @override
  bool operator ==(Object other) =>
      other is WorkshopDownloadProgress &&
      other.bytesDownloaded == bytesDownloaded &&
      other.bytesTotal == bytesTotal &&
      other.state == state;

  @override
  int get hashCode => Object.hash(bytesDownloaded, bytesTotal, state);

  @override
  String toString() =>
      'WorkshopDownloadProgress($bytesDownloaded/$bytesTotal, $state)';
}

/// Visibility of an item (`ERemoteStoragePublishedFileVisibility`).
enum WorkshopVisibility {
  /// Everyone can see it.
  public(0),

  /// Only the author's friends.
  friendsOnly(1),

  /// Only the author.
  private(2),

  /// Reachable by link, not listed.
  unlisted(3);

  const WorkshopVisibility(this.value);

  /// The Steamworks enum value.
  final int value;

  /// Maps a raw Steamworks value; unknown values become [private], the safest.
  static WorkshopVisibility fromValue(int v) => values.firstWhere(
    (e) => e.value == v,
    orElse: () => WorkshopVisibility.private,
  );
}

/// What kind of Workshop content a query returns (`EUGCMatchingUGCType`).
enum WorkshopContentType {
  /// Everything.
  all(-1),

  /// Regular items.
  items(0),

  /// Items sold as microtransactions.
  itemsMtx(1),

  /// Items ready to use in game.
  itemsReadyToUse(2),

  /// Collections.
  collections(3),

  /// Artwork.
  artwork(4),

  /// Videos.
  videos(5),

  /// Screenshots.
  screenshots(6),

  /// Every kind of guide.
  allGuides(7),

  /// Web guides.
  webGuides(8),

  /// Integrated guides.
  integratedGuides(9),

  /// Anything usable in game.
  usableInGame(10),

  /// Controller bindings.
  controllerBindings(11),

  /// Game managed items.
  gameManagedItems(12);

  const WorkshopContentType(this.value);

  /// The Steamworks enum value.
  final int value;
}

/// Sort order of an all-items query (`EUGCQuery`).
enum WorkshopSort {
  /// Best rated first.
  rankedByVote(0),

  /// Newest first.
  rankedByPublicationDate(1),

  /// Most recently accepted for the game first.
  acceptedForGameRankedByAcceptanceDate(2),

  /// Trending over [WorkshopQuery.trendDays].
  rankedByTrend(3),

  /// Favorited by friends.
  favoritedByFriendsRankedByPublicationDate(4),

  /// Created by friends.
  createdByFriendsRankedByPublicationDate(5),

  /// Most reported first.
  rankedByNumTimesReported(6),

  /// Created by followed users.
  createdByFollowedUsersRankedByPublicationDate(7),

  /// Not yet rated by the user.
  notYetRated(8),

  /// Fewest total votes first.
  rankedByTotalVotesAsc(9),

  /// Most up-votes first.
  rankedByVotesUp(10),

  /// Best text match for [WorkshopQuery.searchText].
  rankedByTextSearch(11),

  /// Most unique subscribers first.
  rankedByTotalUniqueSubscriptions(12),

  /// Playtime trend.
  rankedByPlaytimeTrend(13),

  /// Total playtime.
  rankedByTotalPlaytime(14),

  /// Average playtime trend.
  rankedByAveragePlaytimeTrend(15),

  /// Lifetime average playtime.
  rankedByLifetimeAveragePlaytime(16),

  /// Playtime sessions trend.
  rankedByPlaytimeSessionsTrend(17),

  /// Lifetime playtime sessions.
  rankedByLifetimePlaytimeSessions(18),

  /// Most recently updated first.
  rankedByLastUpdatedDate(19);

  const WorkshopSort(this.value);

  /// The Steamworks enum value.
  final int value;
}

/// Which of a user's lists a user query reads (`EUserUGCList`).
enum WorkshopUserList {
  /// Items the user published.
  published(0),

  /// Items the user voted on.
  votedOn(1),

  /// Items the user voted up.
  votedUp(2),

  /// Items the user voted down.
  votedDown(3),

  /// Items marked "vote later".
  willVoteLater(4),

  /// Favorites.
  favorited(5),

  /// Subscriptions.
  subscribed(6),

  /// Items the user used or played.
  usedOrPlayed(7),

  /// Followed items.
  followed(8);

  const WorkshopUserList(this.value);

  /// The Steamworks enum value.
  final int value;
}

/// Sort order of a user query (`EUserUGCListSortOrder`).
enum WorkshopUserSort {
  /// Newest first.
  creationOrderDesc(0),

  /// Oldest first.
  creationOrderAsc(1),

  /// By title.
  titleAsc(2),

  /// Last updated first.
  lastUpdatedDesc(3),

  /// Most recent subscription first.
  subscriptionDateDesc(4),

  /// Best score first.
  voteScoreDesc(5),

  /// Moderation queue order.
  forModeration(6);

  const WorkshopUserSort(this.value);

  /// The Steamworks enum value.
  final int value;
}

/// Counters Steam keeps per item (`EItemStatistic`).
enum WorkshopStatistic {
  /// Subscriptions.
  numSubscriptions(0),

  /// Favorites.
  numFavorites(1),

  /// Followers.
  numFollowers(2),

  /// Unique subscriptions.
  numUniqueSubscriptions(3),

  /// Unique favorites.
  numUniqueFavorites(4),

  /// Unique followers.
  numUniqueFollowers(5),

  /// Unique website views.
  numUniqueWebsiteViews(6),

  /// Report score.
  reportScore(7),

  /// Seconds played, needs [WorkshopQuery.playtimeStatsDays].
  numSecondsPlayed(8),

  /// Playtime sessions, needs [WorkshopQuery.playtimeStatsDays].
  numPlaytimeSessions(9),

  /// Comments.
  numComments(10),

  /// Seconds played in the requested period.
  numSecondsPlayedDuringTimePeriod(11),

  /// Playtime sessions in the requested period.
  numPlaytimeSessionsDuringTimePeriod(12);

  const WorkshopStatistic(this.value);

  /// The Steamworks enum value.
  final int value;
}

/// Kind of an additional preview (`EItemPreviewType`).
enum WorkshopPreviewType {
  /// An image.
  image(0),

  /// A YouTube video.
  youTubeVideo(1),

  /// A Sketchfab model.
  sketchfab(2),

  /// Horizontal-cross environment map.
  environmentMapHorizontalCross(3),

  /// Lat-long environment map.
  environmentMapLatLong(4),

  /// A clip.
  clip(5);

  const WorkshopPreviewType(this.value);

  /// The Steamworks enum value.
  final int value;

  /// Maps a raw value; unknown values become [image].
  static WorkshopPreviewType fromValue(int v) => values.firstWhere(
    (e) => e.value == v,
    orElse: () => WorkshopPreviewType.image,
  );
}

/// An additional preview attached to an item.
class WorkshopPreview {
  /// Creates a preview.
  const WorkshopPreview({
    required this.type,
    required this.urlOrVideoId,
    this.originalFileName,
  });

  /// What the preview is.
  final WorkshopPreviewType type;

  /// Image URL, or the video id for video types.
  final String urlOrVideoId;

  /// Original file name, when Steam reports one.
  final String? originalFileName;

  @override
  String toString() => 'WorkshopPreview($type, $urlOrVideoId)';
}

/// Mature-content flags (`EUGCContentDescriptorID`).
enum WorkshopContentDescriptor {
  /// Nudity or sexual content.
  nudityOrSexualContent(1),

  /// Frequent violence or gore.
  frequentViolenceOrGore(2),

  /// Adult-only sexual content.
  adultOnlySexualContent(3),

  /// Gratuitous sexual content.
  gratuitousSexualContent(4),

  /// Any mature content.
  anyMatureContent(5);

  const WorkshopContentDescriptor(this.value);

  /// The Steamworks enum value.
  final int value;

  /// Maps a raw value, or `null` when unknown.
  static WorkshopContentDescriptor? fromValue(int v) {
    for (final e in values) {
      if (e.value == v) return e;
    }
    return null;
  }
}

/// A Workshop item as returned by a query.
class WorkshopItem {
  /// Creates an item.
  const WorkshopItem({
    required this.id,
    required this.title,
    required this.description,
    required this.ownerSteamId,
    required this.createdAt,
    required this.updatedAt,
    required this.visibility,
    required this.tags,
    required this.fileSize,
    required this.previewFileSize,
    required this.votesUp,
    required this.votesDown,
    required this.score,
    required this.creatorAppId,
    required this.consumerAppId,
    this.addedToUserListAt,
    this.banned = false,
    this.acceptedForUse = true,
    this.tagsTruncated = false,
    this.fileName = '',
    this.url = '',
    this.totalFilesSize = 0,
    this.previewUrl,
    this.metadata,
    this.children = const [],
    this.additionalPreviews = const [],
    this.keyValueTags = const [],
    this.statistics = const {},
    this.contentDescriptors = const [],
  });

  /// Item id.
  final WorkshopItemId id;

  /// Title (up to 128 characters).
  final String title;

  /// Description. Only the beginning of the text unless the query set
  /// [WorkshopQuery.includeLongDescription].
  final String description;

  /// SteamID64 of the author.
  final int ownerSteamId;

  /// Creation time.
  final DateTime createdAt;

  /// Last update time.
  final DateTime updatedAt;

  /// When the item entered the user's list, for user queries.
  final DateTime? addedToUserListAt;

  /// Visibility.
  final WorkshopVisibility visibility;

  /// Whether the item was banned.
  final bool banned;

  /// Whether the game accepted the item.
  final bool acceptedForUse;

  /// Item tags.
  final List<String> tags;

  /// Whether [tags] was cut short by Steam.
  final bool tagsTruncated;

  /// File name of the main content in Steam Cloud, for legacy items.
  final String fileName;

  /// Size of the main content in bytes.
  final int fileSize;

  /// Size of the preview in bytes.
  final int previewFileSize;

  /// External URL for web-hosted items.
  final String url;

  /// Up votes.
  final int votesUp;

  /// Down votes.
  final int votesDown;

  /// Wilson score in `0..1`.
  final double score;

  /// Total size of all files in bytes.
  final int totalFilesSize;

  /// App id of the creating game.
  final int creatorAppId;

  /// App id of the consuming game.
  final int consumerAppId;

  /// Main preview image URL, when requested.
  final String? previewUrl;

  /// Developer metadata, when requested.
  final String? metadata;

  /// Children (collections), when requested.
  final List<WorkshopItemId> children;

  /// Additional previews, when requested.
  final List<WorkshopPreview> additionalPreviews;

  /// Key/value tags (a key can repeat), when requested.
  final List<MapEntry<String, String>> keyValueTags;

  /// Counters, only those Steam returned.
  final Map<WorkshopStatistic, int> statistics;

  /// Mature-content flags.
  final List<WorkshopContentDescriptor> contentDescriptors;

  @override
  String toString() => 'WorkshopItem(${id.value}, "$title")';
}

/// Parameters of a Workshop query.
class WorkshopQuery {
  /// A query over every item of the app. Page numbers start at 1.
  const WorkshopQuery({
    this.sort = WorkshopSort.rankedByVote,
    this.contentType = WorkshopContentType.items,
    this.page = 1,
    this.searchText,
    this.requiredTags = const [],
    this.excludedTags = const [],
    this.matchAnyTag = false,
    this.requiredKeyValueTags = const {},
    this.language,
    this.trendDays,
    this.playtimeStatsDays,
    this.includeLongDescription = false,
    this.includeMetadata = false,
    this.includeChildren = false,
    this.includeAdditionalPreviews = false,
    this.includeKeyValueTags = false,
    this.includePreviewUrl = true,
    this.includeStatistics = false,
    this.allowCachedResponseFor,
    this.appId,
    this.creatorAppId,
    this.userList,
    this.userSort = WorkshopUserSort.creationOrderDesc,
    this.userAccountId,
  }) : assert(page >= 1, 'page starts at 1');

  /// A query over one of a user's lists. [accountId] defaults to the player.
  const WorkshopQuery.user({
    required WorkshopUserList list,
    WorkshopUserSort sort = WorkshopUserSort.creationOrderDesc,
    int? accountId,
    this.contentType = WorkshopContentType.items,
    this.page = 1,
    this.requiredTags = const [],
    this.excludedTags = const [],
    this.matchAnyTag = false,
    this.language,
    this.includeLongDescription = false,
    this.includeMetadata = false,
    this.includeChildren = false,
    this.includeAdditionalPreviews = false,
    this.includeKeyValueTags = false,
    this.includePreviewUrl = true,
    this.includeStatistics = false,
    this.allowCachedResponseFor,
    this.appId,
    this.creatorAppId,
  }) : userList = list,
       userSort = sort,
       userAccountId = accountId,
       sort = WorkshopSort.rankedByVote,
       searchText = null,
       requiredKeyValueTags = const {},
       trendDays = null,
       playtimeStatsDays = null,
       assert(page >= 1, 'page starts at 1');

  /// Order of an all-items query. Ignored for user queries.
  final WorkshopSort sort;

  /// Kind of content.
  final WorkshopContentType contentType;

  /// 1-based page, 50 items per page.
  final int page;

  /// Free-text search; pair it with [WorkshopSort.rankedByTextSearch].
  final String? searchText;

  /// Items must have these tags.
  final List<String> requiredTags;

  /// Items must not have these tags.
  final List<String> excludedTags;

  /// With several [requiredTags], match any instead of all.
  final bool matchAnyTag;

  /// Items must have these key/value tags.
  final Map<String, String> requiredKeyValueTags;

  /// API language, for example `spanish`.
  final String? language;

  /// Window for [WorkshopSort.rankedByTrend], in days.
  final int? trendDays;

  /// Fills the playtime statistics over this many days.
  final int? playtimeStatsDays;

  /// Fetch the full description (up to 8000 bytes per item).
  ///
  /// Off by default, so listings stay light: Steam then returns only the
  /// beginning of the text.
  final bool includeLongDescription;

  /// Fetch developer metadata.
  final bool includeMetadata;

  /// Fetch collection children.
  final bool includeChildren;

  /// Fetch additional previews.
  final bool includeAdditionalPreviews;

  /// Fetch key/value tags.
  final bool includeKeyValueTags;

  /// Fetch the main preview URL.
  final bool includePreviewUrl;

  /// Fetch the item counters.
  final bool includeStatistics;

  /// Accept a cached answer up to this old.
  final Duration? allowCachedResponseFor;

  /// Consumer app id; defaults to the running app.
  final int? appId;

  /// Creator app id; defaults to the running app.
  final int? creatorAppId;

  /// Set for user queries.
  final WorkshopUserList? userList;

  /// Order of a user query.
  final WorkshopUserSort userSort;

  /// Account id (low 32 bits of the SteamID64) for a user query.
  final int? userAccountId;

  /// Whether this reads a user list instead of all items.
  bool get isUserQuery => userList != null;

  /// A copy with the given fields replaced. It cannot reset a field to `null`.
  WorkshopQuery copyWith({
    WorkshopSort? sort,
    WorkshopContentType? contentType,
    int? page,
    String? searchText,
    List<String>? requiredTags,
    List<String>? excludedTags,
    bool? matchAnyTag,
    Map<String, String>? requiredKeyValueTags,
    String? language,
    int? trendDays,
    int? playtimeStatsDays,
    bool? includeLongDescription,
    bool? includeMetadata,
    bool? includeChildren,
    bool? includeAdditionalPreviews,
    bool? includeKeyValueTags,
    bool? includePreviewUrl,
    bool? includeStatistics,
    Duration? allowCachedResponseFor,
    int? appId,
    int? creatorAppId,
    WorkshopUserList? userList,
    WorkshopUserSort? userSort,
    int? userAccountId,
  }) => WorkshopQuery(
    sort: sort ?? this.sort,
    contentType: contentType ?? this.contentType,
    page: page ?? this.page,
    searchText: searchText ?? this.searchText,
    requiredTags: requiredTags ?? this.requiredTags,
    excludedTags: excludedTags ?? this.excludedTags,
    matchAnyTag: matchAnyTag ?? this.matchAnyTag,
    requiredKeyValueTags: requiredKeyValueTags ?? this.requiredKeyValueTags,
    language: language ?? this.language,
    trendDays: trendDays ?? this.trendDays,
    playtimeStatsDays: playtimeStatsDays ?? this.playtimeStatsDays,
    includeLongDescription:
        includeLongDescription ?? this.includeLongDescription,
    includeMetadata: includeMetadata ?? this.includeMetadata,
    includeChildren: includeChildren ?? this.includeChildren,
    includeAdditionalPreviews:
        includeAdditionalPreviews ?? this.includeAdditionalPreviews,
    includeKeyValueTags: includeKeyValueTags ?? this.includeKeyValueTags,
    includePreviewUrl: includePreviewUrl ?? this.includePreviewUrl,
    includeStatistics: includeStatistics ?? this.includeStatistics,
    allowCachedResponseFor:
        allowCachedResponseFor ?? this.allowCachedResponseFor,
    appId: appId ?? this.appId,
    creatorAppId: creatorAppId ?? this.creatorAppId,
    userList: userList ?? this.userList,
    userSort: userSort ?? this.userSort,
    userAccountId: userAccountId ?? this.userAccountId,
  );
}

/// One page of query results.
class WorkshopPage {
  /// Creates a page.
  const WorkshopPage({
    required this.items,
    required this.page,
    required this.totalMatching,
    this.cachedResponse = false,
  });

  /// Items on this page.
  final List<WorkshopItem> items;

  /// The 1-based page number.
  final int page;

  /// How many items match in total.
  final int totalMatching;

  /// Whether Steam answered from its cache.
  final bool cachedResponse;

  /// Whether a later page can hold more items.
  bool get hasMore => totalMatching > page * 50;

  @override
  String toString() =>
      'WorkshopPage(page $page, ${items.length}/$totalMatching)';
}

/// Type of item to create (`EWorkshopFileType`).
enum WorkshopFileType {
  /// A normal Workshop item.
  community(0),

  /// A microtransaction item.
  microtransaction(1),

  /// A collection of items.
  collection(2),

  /// Artwork.
  art(3),

  /// A video.
  video(4),

  /// A screenshot.
  screenshot(5),

  /// A game.
  game(6),

  /// Software.
  software(7),

  /// A concept.
  concept(8),

  /// A web guide.
  webGuide(9),

  /// An integrated guide.
  integratedGuide(10),

  /// Merchandise.
  merch(11),

  /// A controller binding.
  controllerBinding(12),

  /// A game managed item.
  gameManagedItem(15);

  const WorkshopFileType(this.value);

  /// The Steamworks enum value.
  final int value;
}

/// A preview file or video to add to an item.
class WorkshopPreviewUpload {
  /// A local preview image or file.
  const WorkshopPreviewUpload.file(
    this.fileOrVideoId, {
    this.type = WorkshopPreviewType.image,
  });

  /// A YouTube video, by video id.
  const WorkshopPreviewUpload.youTube(this.fileOrVideoId)
    : type = WorkshopPreviewType.youTubeVideo;

  /// Local path, or the YouTube video id.
  final String fileOrVideoId;

  /// What it is.
  final WorkshopPreviewType type;
}

/// The fields to set when creating or updating an item. Only non-null fields
/// are sent, so an update changes just what you set.
class WorkshopItemUpdate {
  /// Creates an update.
  const WorkshopItemUpdate({
    this.title,
    this.description,
    this.metadata,
    this.visibility,
    this.tags,
    this.contentFolder,
    this.previewFile,
    this.language,
    this.replaceKeyValueTags,
    this.additionalPreviews = const [],
    this.contentDescriptors = const [],
    this.allowAdminTags = false,
  });

  /// Title, up to 128 characters.
  final String? title;

  /// Description, up to 8000 characters.
  final String? description;

  /// Developer metadata, up to 5000 bytes.
  final String? metadata;

  /// Visibility. Leave `null` to keep it (new items start private).
  final WorkshopVisibility? visibility;

  /// Replaces all tags when set.
  final List<String>? tags;

  /// Local folder uploaded as the item's content.
  final String? contentFolder;

  /// Local image used as the main preview.
  final String? previewFile;

  /// Language of [title] and [description] (API language code).
  final String? language;

  /// When set, removes every key/value tag and adds these.
  final List<MapEntry<String, String>>? replaceKeyValueTags;

  /// Previews to add.
  final List<WorkshopPreviewUpload> additionalPreviews;

  /// Mature-content flags to add.
  final List<WorkshopContentDescriptor> contentDescriptors;

  /// Allow admin-only tags.
  final bool allowAdminTags;

  /// Longest title Steam accepts.
  static const int maxTitleLength = 128;

  /// Longest description Steam accepts.
  static const int maxDescriptionLength = 8000;

  /// Largest metadata Steam accepts, in bytes.
  static const int maxMetadataBytes = 5000;
}

/// Outcome of creating or submitting an item.
class WorkshopPublishResult {
  /// Creates a result.
  const WorkshopPublishResult({
    required this.id,
    required this.needsLegalAgreement,
  });

  /// The item.
  final WorkshopItemId id;

  /// The author must accept the Workshop legal agreement before the item
  /// becomes visible. Send them to [legalAgreementUri].
  final bool needsLegalAgreement;

  /// Page where the author accepts the agreement.
  Uri get legalAgreementUri =>
      Uri.parse('steam://url/CommunityFilePage/${id.value}');

  @override
  String toString() =>
      'WorkshopPublishResult(${id.value}, legal=$needsLegalAgreement)';
}

/// Stage of an upload (`EItemUpdateStatus`).
enum WorkshopUploadStage {
  /// Handle invalid or the job finished.
  invalid,

  /// Processing configuration.
  preparingConfig,

  /// Reading content files.
  preparingContent,

  /// Uploading content.
  uploadingContent,

  /// Uploading the preview.
  uploadingPreviewFile,

  /// Committing changes.
  committingChanges;

  /// Maps a raw `EItemUpdateStatus`.
  static WorkshopUploadStage fromValue(int v) =>
      v >= 0 && v < values.length ? values[v] : invalid;
}

/// Progress of an upload.
class WorkshopUploadProgress {
  /// Creates a progress snapshot.
  const WorkshopUploadProgress({
    required this.stage,
    required this.bytesProcessed,
    required this.bytesTotal,
  });

  /// Current stage.
  final WorkshopUploadStage stage;

  /// Bytes handled in this stage.
  final int bytesProcessed;

  /// Bytes to handle in this stage, `0` when unknown.
  final int bytesTotal;

  /// Fraction of the current stage, or `null` when unknown.
  double? get fraction =>
      bytesTotal > 0 ? (bytesProcessed / bytesTotal).clamp(0.0, 1.0) : null;

  @override
  String toString() =>
      'WorkshopUploadProgress($stage, $bytesProcessed/$bytesTotal)';
}

/// The player's vote on an item.
enum WorkshopVote {
  /// Voted up.
  up,

  /// Voted down.
  down,

  /// Has not voted.
  none,
}

/// An event from the Workshop. Switch over it exhaustively.
sealed class WorkshopEvent {
  const WorkshopEvent();
}

/// An item finished installing or updating on disk.
final class WorkshopItemInstalled extends WorkshopEvent {
  /// Creates the event.
  const WorkshopItemInstalled(this.id);

  /// The item.
  final WorkshopItemId id;
}

/// A requested download finished, successfully or not.
final class WorkshopDownloadFinished extends WorkshopEvent {
  /// Creates the event.
  const WorkshopDownloadFinished(this.id, {required this.success, this.result});

  /// The item.
  final WorkshopItemId id;

  /// Whether it downloaded.
  final bool success;

  /// The raw `EResult`.
  final int? result;
}

/// The player subscribed to an item (for example on the Steam website).
final class WorkshopItemSubscribed extends WorkshopEvent {
  /// Creates the event.
  const WorkshopItemSubscribed(this.id);

  /// The item.
  final WorkshopItemId id;
}

/// The player unsubscribed from an item.
final class WorkshopItemUnsubscribed extends WorkshopEvent {
  /// Creates the event.
  const WorkshopItemUnsubscribed(this.id);

  /// The item.
  final WorkshopItemId id;
}

/// The set of subscribed items changed; call
/// `SteamWorkshop.getSubscribedItems` again.
final class WorkshopSubscriptionsChanged extends WorkshopEvent {
  /// Creates the event.
  const WorkshopSubscriptionsChanged();
}

/// A Workshop call failed with a Steam result code.
///
/// Connectivity problems (`NoConnection`, `Timeout`, `ServiceUnavailable`)
/// are thrown as [NetworkException] instead.
class WorkshopException extends PlatformOperationException {
  /// Creates the exception for the raw [eresult].
  const WorkshopException(super.message, {required this.eresult, super.cause})
    : super(code: 'eresult:$eresult');

  /// The raw `EResult` Steam returned.
  final int eresult;

  /// `k_EResultFileNotFound`: the item does not exist.
  bool get isNotFound => eresult == 9;

  /// `k_EResultAccessDenied` or `InsufficientPrivilege`.
  bool get isAccessDenied => eresult == 15 || eresult == 24;

  /// `k_EResultLimitExceeded`: quota exceeded (for example Steam Cloud).
  bool get isLimitExceeded => eresult == 25;
}
