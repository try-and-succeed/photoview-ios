import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:chewie/chewie.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:video_player/video_player.dart';

import '../api/models.dart';
import '../api/session.dart';
import '../l10n/app_localizations.dart';
import '../l10n/error_messages.dart';
import '../screens/album_screen.dart';
import '../state/album_playlist.dart';
import '../state/auth.dart';
import '../state/library.dart';
import '../state/slideshow.dart';
import 'gallery_tap_detector.dart';
import 'media_details_sheet.dart';
import 'photo_faces.dart';
import 'slideshow_seconds.dart';

/// Completes once the gallery is closed.
Future<void> showFullscreenGallery(
  BuildContext context, {
  required List<MediaItem> media,
  required int initialIndex,
  void Function(int index)? onIndexChanged,
  bool showFaces = false,
  bool showAlbumLink = false,
  AlbumPlaylist? playlist,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => FullscreenGallery(
        media: media,
        initialIndex: initialIndex,
        onIndexChanged: onIndexChanged,
        showFaces: showFaces,
        showAlbumLink: showAlbumLink,
        playlist: playlist,
      ),
    ),
  );
}

class FullscreenGallery extends ConsumerStatefulWidget {
  final List<MediaItem> media;
  final int initialIndex;
  final void Function(int index)? onIndexChanged;

  /// Whether the faces are framed from the start — for photos opened to be
  /// checked, where the frames are the point.
  final bool showFaces;

  /// Whether there is a button that opens the photo on screen in its album.
  /// Only where the photos come from many albums, such as a person's page.
  final bool showAlbumLink;

  /// Set when albums are played rather than looked through: the slideshow
  /// starts by itself and shows videos too, each to its end, and [media] —
  /// the playlist's own list — may still be growing.
  final AlbumPlaylist? playlist;

  const FullscreenGallery({
    super.key,
    required this.media,
    required this.initialIndex,
    this.onIndexChanged,
    this.showFaces = false,
    this.showAlbumLink = false,
    this.playlist,
  });

  @override
  ConsumerState<FullscreenGallery> createState() => _FullscreenGalleryState();
}

/// What a key does in the gallery.
enum GalleryAction { previous, next, close, info }

/// The gallery's keys, for tablets and phones with a keyboard attached.
@visibleForTesting
GalleryAction? galleryActionFor(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.pageUp) {
    return GalleryAction.previous;
  }
  if (key == LogicalKeyboardKey.arrowRight ||
      key == LogicalKeyboardKey.pageDown) {
    return GalleryAction.next;
  }
  if (key == LogicalKeyboardKey.escape) return GalleryAction.close;
  if (key == LogicalKeyboardKey.keyI) return GalleryAction.info;
  return null;
}

const _pageTurn = Duration(milliseconds: 250);

class _FullscreenGalleryState extends ConsumerState<FullscreenGallery> {
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;

  /// Whether the bar with the position and actions is showing. A tap on a
  /// photo toggles it, so nothing lies over the picture while looking at it.
  bool _controlsVisible = true;

  /// Waiting out the current picture, when there is a slideshow running.
  Timer? _slideshow;

  bool _playing = false;

  /// The page whose video has ended or cannot be played, while it is shown.
  int? _doneVideo;

  /// What the slideshow's button last asked of the video on page [index], for
  /// as long as that page is shown: pausing the one pauses the other.
  final _videoOrder = ValueNotifier<({int index, bool play})?>(null);

  /// Whether the slideshow reached the last item before the rest arrived.
  bool _waitingForMore = false;

  /// Whether the faces found on the photos are framed and named. Kept while
  /// paging, so someone going through a set of photos to sort people out
  /// does not have to switch it on again on each one.
  late bool _showFaces = widget.showFaces;

  /// The box each page's photo is drawn in, by index, to map a tap onto it.
  final _photoKeys = <int, GlobalKey>{};

  /// Read afresh in `build`, so a change made in the settings takes hold on
  /// the next picture instead of only on the next slideshow.
  Duration _interval = const Duration(seconds: defaultSlideshowSeconds);

  /// Captured while the widget is alive. `ref` is not usable from `dispose`,
  /// and leaving the screen held awake after the gallery closes would be the
  /// worst of the failures available here.
  late final Future<void> Function(bool) _screenAwake = ref.read(
    screenAwakeProvider,
  );

  @override
  void initState() {
    super.initState();
    final playlist = widget.playlist;
    if (playlist == null) return;

    playlist.addListener(_onPlaylistChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_playing && _canPlay) _toggleSlideshow();
    });
  }

  void _onPlaylistChanged() {
    if (!mounted) return;
    setState(() {});

    // What has arrived plays on; only that the rest is missing is said.
    final error = widget.playlist?.error;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(describeError(error, AppLocalizations.of(context))),
        ),
      );
    }
    if (_waitingForMore) _turn();
  }

  @override
  void dispose() {
    widget.playlist?.removeListener(_onPlaylistChanged);
    final wasPlaying = _playing;
    _slideshow?.cancel();
    if (wasPlaying) _keepScreenAwake(false);

    _controller.dispose();
    _videoOrder.dispose();
    // Hidden controls also hid the system bars; the rest of the app expects
    // them back.
    if (!_controlsVisible) _showSystemBars(true);
    super.dispose();
  }

  void _keepScreenAwake(bool awake) {
    // A device that refuses is not a reason to refuse the slideshow.
    _screenAwake(awake).catchError((_) {});
  }

  bool _inSlideshow(MediaItem item) =>
      widget.playlist != null || item.type != MediaType.video;

  /// The next item of the slideshow after [from], wrapping around, or null
  /// when there is none — or none yet, while the playlist is still loading.
  ///
  /// Outside a playlist, videos are stepped over rather than shown for the
  /// interval: cutting one off after five seconds is worse than leaving it
  /// out of the slideshow.
  int? _nextInSlideshow(int from) {
    final count = widget.media.length;
    for (var step = 1; step <= count; step++) {
      if (from + step >= count && (widget.playlist?.loading ?? false)) {
        return null;
      }
      final candidate = (from + step) % count;
      if (_inSlideshow(widget.media[candidate])) return candidate;
    }
    return null;
  }

  bool get _canPlay => widget.media.any(_inSlideshow);

  void _toggleSlideshow() {
    // A video that has ended stays at its end; playing on would restart it.
    if (_doneVideo != _index) {
      _videoOrder.value = (index: _index, play: !_playing);
    }

    if (_playing) {
      _slideshow?.cancel();
      _slideshow = null;
      _waitingForMore = false;
      setState(() => _playing = false);
      _keepScreenAwake(false);
      return;
    }

    _keepScreenAwake(true);
    setState(() => _playing = true);
    _scheduleNext();
    // Nothing should lie over the pictures once they are showing themselves.
    _setControlsVisible(false);
  }

  /// One picture at a time rather than a periodic timer: the interval is read
  /// again for each, so changing the setting mid-slideshow is felt at once.
  ///
  /// A video has no interval. It turns the page itself, once it has ended
  /// (see [_onVideoDone]). Outside a playlist that is one the user swiped to.
  void _scheduleNext() {
    _slideshow?.cancel();
    _waitingForMore = false;
    if (widget.media[_index].type == MediaType.video && _doneVideo != _index) {
      return;
    }
    _slideshow = Timer(_interval, _turn);
  }

  void _turn() {
    if (!mounted || !_playing) return;

    final next = _nextInSlideshow(_index);
    if (next == null) {
      _waitingForMore = widget.playlist?.loading ?? false;
      return;
    }
    if (next == _index && widget.media[_index].type == MediaType.video) {
      // Nothing but this one video, and it has been played.
      _toggleSlideshow();
      _setControlsVisible(true);
      return;
    }

    // Brought up by a tap, perhaps over a video, where a second tap belongs
    // to the player and does not put them away again.
    if (widget.playlist != null) _setControlsVisible(false);

    if (widget.playlist != null && (next - _index).abs() > 1) {
      // Back to the start: gliding there would open every page in between,
      // and start the videos on them.
      _controller.jumpToPage(next);
    } else {
      _controller.animateToPage(
        next,
        duration: _pageTurn,
        curve: Curves.easeInOut,
      );
    }
    _scheduleNext();
  }

  /// The video on page [index] has ended, or [failed] to play. A failure
  /// stays up for one interval, to be read.
  void _onVideoDone(int index, {required bool failed}) {
    if (!mounted || index != _index) return;
    _doneVideo = index;
    if (!_playing) return;
    failed ? _scheduleNext() : _turn();
  }

  /// The page waits while the choice is open, rather than turn behind it.
  Future<void> _chooseInterval() async {
    _slideshow?.cancel();
    await chooseSlideshowSeconds(context, ref);
    if (mounted && _playing) _scheduleNext();
  }

  static void _showSystemBars(bool visible) {
    SystemChrome.setEnabledSystemUIMode(
      visible ? SystemUiMode.manual : SystemUiMode.immersiveSticky,
      overlays: visible ? SystemUiOverlay.values : null,
    );
  }

  void _setControlsVisible(bool visible) {
    if (visible == _controlsVisible) return;
    setState(() => _controlsVisible = visible);
    _showSystemBars(visible);
  }

  void _toggleControls() => _setControlsVisible(!_controlsVisible);

  /// A tap on a photo: on a framed face it files that face elsewhere,
  /// anywhere else it shows or hides the controls as it always has.
  ///
  /// Worked out here rather than by the frames themselves, because the photo
  /// view claims every tap on the photo — a frame never got one. The tap is
  /// mapped onto the photo's own box, as drawn, so it finds the face under
  /// the finger at any zoom.
  ///
  /// Taps come from [GalleryTapDetector], not from the photo view, which
  /// loses them on a zoomed photo.
  void _onPhotoTap(Offset global) {
    final index = _index;
    final item = widget.media[index];
    if (item.type == MediaType.video) {
      // Its own controls come and go with the same tap. Ours only come, or
      // a slideshow of videos could never be stopped.
      _setControlsVisible(true);
      return;
    }

    final faces = _showFaces
        ? ref.read(mediaFacesProvider(item.id)).valueOrNull
        : null;
    final photo = _photoKeys[index]?.currentContext?.findRenderObject();

    if (faces != null && faces.isNotEmpty && photo is RenderBox) {
      final point = photoPointAt(photo, global);
      final face = point == null ? null : faceAt(faces, point);
      if (face != null) {
        assignPhotoFace(context, ref, face);
        return;
      }
    }

    _toggleControls();
  }

  /// Everything known about the photo on screen — camera data, the files it
  /// can be downloaded as, its public links — without leaving the gallery.
  void _showInfo() {
    showMediaDetails(
      context,
      media: widget.media,
      initialIndex: _index,
      showPreview: false,
    );
  }

  /// The button that leaves for the album of the photo on screen. Waits for
  /// the photo's details, which name the album; the page asks for them
  /// anyway, for the full image, so they are usually there already.
  Widget _albumButton(BuildContext context) {
    final item = widget.media[_index];
    final album = ref
        .watch(mediaDetailsProvider(item.id))
        .valueOrNull
        ?.album;

    return IconButton(
      icon: const Icon(Icons.photo_album_outlined),
      disabledColor: Colors.white38,
      tooltip: AppLocalizations.of(context).galleryShowInAlbum,
      onPressed: album == null
          ? null
          : () => Navigator.of(context).pushReplacement(
              // In place of the gallery, so Back from the album returns to
              // the page the gallery was opened from rather than to a photo
              // that is open again in the album already.
              MaterialPageRoute<void>(
                builder: (_) => AlbumScreen(
                  albumId: album.id,
                  title: album.title,
                  openMediaId: item.id,
                  showFaces: _showFaces,
                ),
              ),
            ),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    switch (galleryActionFor(event.logicalKey)) {
      case GalleryAction.previous:
        _controller.previousPage(duration: _pageTurn, curve: Curves.easeOut);
        return KeyEventResult.handled;
      case GalleryAction.next:
        _controller.nextPage(duration: _pageTurn, curve: Curves.easeOut);
        return KeyEventResult.handled;
      case GalleryAction.close:
        Navigator.of(context).maybePop();
        return KeyEventResult.handled;
      case GalleryAction.info:
        _showInfo();
        return KeyEventResult.handled;
      case null:
        // Any other key — Tab above all — brings the controls back, so focus
        // moves onto buttons that can be seen. Hidden controls stay in the
        // tree and reachable; they are only faded out, never removed.
        _setControlsVisible(true);
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);

    _interval = Duration(
      seconds:
          ref.watch(slideshowSecondsProvider).valueOrNull ??
          defaultSlideshowSeconds,
    );

    // A change made while the slideshow runs takes hold at once, rather than
    // after the picture on screen has waited out the old interval — which,
    // when the old one was a minute, feels like the setting did nothing.
    ref.listen(slideshowSecondsProvider, (_, next) {
      // Taken from the notification rather than from the field: this runs
      // before the rebuild that would have set it.
      final seconds = next.valueOrNull;
      if (seconds != null) _interval = Duration(seconds: seconds);

      if (_playing) _scheduleNext();
    });

    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: _scaffold(session),
    );
  }

  Widget _scaffold(Session? session) {
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: AnimatedOpacity(
          opacity: _controlsVisible ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: IgnorePointer(
            ignoring: !_controlsVisible,
            child: AppBar(
              backgroundColor: Colors.black38,
              foregroundColor: Colors.white,
              titleSpacing: 0,
              // Shrinks rather than losing its end: next to all the buttons,
              // a narrow phone has little room for "1200 / 3400".
              title: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '${_index + 1} / ${widget.media.length}'
                  '${widget.playlist?.loading ?? false ? ' …' : ''}',
                  style: const TextStyle(fontSize: 15),
                ),
              ),
              actions: [
                if (_canPlay)
                  IconButton(
                    icon: Icon(
                      _playing ? Icons.pause : Icons.slideshow_outlined,
                    ),
                    tooltip: _playing
                        ? AppLocalizations.of(context).slideshowStop
                        : AppLocalizations.of(context).slideshowStart,
                    onPressed: _toggleSlideshow,
                  ),
                // Only with a slideshow on: elsewhere it would mean nothing.
                if (_playing || widget.playlist != null)
                  IconButton(
                    icon: const Icon(Icons.timer_outlined),
                    tooltip: AppLocalizations.of(
                      context,
                    ).settingsSlideshowSeconds,
                    onPressed: _chooseInterval,
                  ),
                // Videos have no faces the server would have looked for.
                if (widget.media[_index].type != MediaType.video)
                  IconButton(
                    icon: Icon(_showFaces ? Icons.face : Icons.face_outlined),
                    tooltip: _showFaces
                        ? AppLocalizations.of(context).galleryFacesHide
                        : AppLocalizations.of(context).galleryFacesShow,
                    isSelected: _showFaces,
                    onPressed: () => setState(() => _showFaces = !_showFaces),
                  ),
                if (_showFaces && widget.media[_index].type != MediaType.video)
                  VerifyPhotoFacesButton(
                    mediaId: widget.media[_index].id,
                    // Not past the last photo: there is nothing to move to.
                    onNext: _index < widget.media.length - 1
                        ? () => _controller.nextPage(
                            duration: _pageTurn,
                            curve: Curves.easeInOut,
                          )
                        : null,
                  ),
                if (widget.showAlbumLink) _albumButton(context),
                IconButton(
                  icon: const Icon(Icons.info_outline),
                  tooltip: AppLocalizations.of(context).galleryInfo,
                  onPressed: _showInfo,
                ),
              ],
            ),
          ),
        ),
      ),
      body: session == null
          ? const SizedBox.shrink()
          : GalleryTapDetector(onTap: _onPhotoTap, child: _gallery(session)),
    );
  }

  Widget _gallery(Session session) => PhotoViewGallery.builder(
    pageController: _controller,
    itemCount: widget.media.length,
    backgroundDecoration: const BoxDecoration(color: Colors.black),
    onPageChanged: (index) {
      setState(() => _index = index);
      _doneVideo = null;
      _videoOrder.value = null;
      // Every page gets its full time, also after a swipe: what was left of
      // the last one's would turn it away at once, or cut a video off.
      if (_playing) _scheduleNext();
      widget.onIndexChanged?.call(index);
    },
    builder: (context, index) {
      final item = widget.media[index];

      if (item.type == MediaType.video) {
        return PhotoViewGalleryPageOptions.customChild(
          child: _VideoPage(
            mediaId: item.id,
            index: index,
            order: _videoOrder,
            onDone: ({required failed}) => _onVideoDone(index, failed: failed),
          ),
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.contained,
        );
      }

      final thumbnail = item.thumbnail;
      if (thumbnail == null ||
          thumbnail.url.isEmpty ||
          thumbnail.width <= 0 ||
          thumbnail.height <= 0) {
        return PhotoViewGalleryPageOptions.customChild(
          child: const Center(
            child: Icon(
              Icons.broken_image_outlined,
              color: Colors.white38,
              size: 48,
            ),
          ),
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.contained,
        );
      }

      // A custom child rather than an image provider, so the page
      // can show the thumbnail at once and fade the full image in
      // over it. Only the aspect ratio of childSize matters: zoom
      // scales the canvas, and the full image is drawn from its own
      // pixels at whatever scale that is.
      return PhotoViewGalleryPageOptions.customChild(
        child: _PhotoPage(
          key: _photoKeys.putIfAbsent(index, GlobalKey.new),
          item: item,
          session: session,
          showFaces: _showFaces,
        ),
        childSize: Size(
          thumbnail.width.toDouble(),
          thumbnail.height.toDouble(),
        ),
        heroAttributes: PhotoViewHeroAttributes(tag: item.id),
        minScale: PhotoViewComputedScale.contained,
        maxScale: PhotoViewComputedScale.covered * 4,
      );
    },
  );
}

/// Longest side, in pixels, a full image is decoded at.
///
/// The full rendition of a JPEG is the original, and a 24-megapixel original
/// decodes to around 96 MB; the gallery keeps the neighbouring pages alive as
/// well. 4096 is still more than twice a phone screen's long side, so zooming
/// in stays sharp well past the thumbnail.
const fullImageDecodeLimit = 4096;

/// The renditions a gallery page layers, bottom to top.
///
/// The thumbnail is shown at once; the full image, once the details that name
/// it have arrived, is faded in over it. No full layer when the details are
/// not in yet, have none, or name the thumbnail itself.
@visibleForTesting
List<Thumbnail> galleryLayers(MediaItem item, MediaDetails? details) {
  final thumbnail = item.thumbnail;
  final full = details?.highRes;

  return [
    ?thumbnail,
    if (full != null && full.url.isNotEmpty && full.url != thumbnail?.url) full,
  ];
}

/// One photo: the thumbnail straight away, the full image over it when ready.
///
/// The full image comes from the details query, asked per page as it is
/// shown, rather than from the grid queries — those fetch hundreds of items
/// at once, and only the few actually opened need it.
class _PhotoPage extends ConsumerWidget {
  final MediaItem item;
  final Session session;

  /// Whether the faces are framed over the photo — inside the page, so they
  /// zoom and pan with it.
  final bool showFaces;

  const _PhotoPage({
    super.key,
    required this.item,
    required this.session,
    this.showFaces = false,
  });

  ImageProvider _provider(Thumbnail rendition) => CachedNetworkImageProvider(
    session.resolve(rendition.url).toString(),
    cacheKey: session.cacheKeyFor(rendition.url),
    headers: session.headers,
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final details = ref.watch(mediaDetailsProvider(item.id)).valueOrNull;
    final layers = galleryLayers(item, details);

    return Stack(
      fit: StackFit.expand,
      children: [
        for (final (index, rendition) in layers.indexed)
          if (index == 0)
            Image(
              image: _provider(rendition),
              fit: BoxFit.contain,
              gaplessPlayback: true,
            )
          else
            Image(
              image: ResizeImage(
                _provider(rendition),
                width: fullImageDecodeLimit,
                height: fullImageDecodeLimit,
                policy: ResizeImagePolicy.fit,
                allowUpscaling: false,
              ),
              fit: BoxFit.contain,
              frameBuilder: (context, child, frame, synchronous) =>
                  AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: synchronous
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    child: child,
                  ),
              // A full image that fails to load leaves the thumbnail showing,
              // which is still a picture of the right thing.
              errorBuilder: (context, error, stack) => const SizedBox.shrink(),
            ),
        if (showFaces) PhotoFacesOverlay(mediaId: item.id),
      ],
    );
  }
}

/// Videos are streamed from the `videoWeb` rendition, which is only present on
/// the details query, so the page resolves it on demand.
class _VideoPage extends ConsumerStatefulWidget {
  final String mediaId;

  /// The video has played to its end, or cannot be played.
  final void Function({required bool failed}) onDone;

  final int index;

  /// Pauses or resumes the video when it names this page's [index].
  final ValueListenable<({int index, bool play})?> order;

  const _VideoPage({
    required this.mediaId,
    required this.index,
    required this.order,
    required this.onDone,
  });

  @override
  ConsumerState<_VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends ConsumerState<_VideoPage> {
  VideoPlayerController? _videoController;
  ChewieController? _chewieController;
  String? _error;

  bool _started = false;
  bool _completed = false;
  bool _failed = false;

  /// What the slideshow wants of this video; null when it has not said.
  bool? get _ordered {
    final order = widget.order.value;
    return order?.index == widget.index ? order?.play : null;
  }

  @override
  void initState() {
    super.initState();
    widget.order.addListener(_onOrder);
  }

  void _onOrder() {
    // Before the player is ready, [_setup] looks at the order itself.
    if (_chewieController == null) return;
    final play = _ordered;
    if (play == null) return;
    unawaited(play ? _videoController?.play() : _videoController?.pause());
  }

  void _onPlayerChanged() {
    final value = _videoController?.value;
    if (value == null) return;
    if (value.hasError) _reportFailure();

    final completed = value.isCompleted;
    if (completed == _completed) return;
    _completed = completed;
    if (completed) widget.onDone(failed: false);
  }

  /// Once only, after the frame: some failures are found while building.
  void _reportFailure() {
    if (_failed) return;
    _failed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onDone(failed: true);
    });
  }

  Future<void> _setup(Session session, String url) async {
    // Asked for after every build until the player is there. Taken before the
    // first await: opening the address takes time, and each build in between
    // would start a player of its own, heard but never shown or stopped.
    if (_started) return;
    _started = true;

    // Inside the try along with the playing: opening the loopback server can
    // fail too — a session that ended under it, a media URL that does not
    // belong to the instance, a port that cannot be bound — and outside it
    // those left the spinner turning with nothing ever said.
    try {
      // Through the app's own server rather than straight at the instance:
      // the player does its own TLS against the system trust store, so a
      // certificate accepted in this app — a self-hosted authority, which is
      // the normal case here — is unknown to it and every video fails with
      // "Source error". See [MediaProxy]. The auth cookie is added upstream,
      // which is why none is set here.
      final address = await ref.read(mediaProxyProvider).serve(session, url);
      if (!mounted) return;

      final controller = VideoPlayerController.networkUrl(address);
      _videoController = controller;

      await controller.initialize();
      if (!mounted) return;
      controller.addListener(_onPlayerChanged);

      setState(() {
        _chewieController = ChewieController(
          videoPlayerController: controller,
          autoPlay: _ordered ?? true,
          looping: false,
          aspectRatio: controller.value.aspectRatio,
        );
      });
    } catch (error) {
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        setState(() => _error = describeError(error, l10n));
        _reportFailure();
      }
    }
  }

  @override
  void dispose() {
    widget.order.removeListener(_onOrder);
    _videoController?.removeListener(_onPlayerChanged);
    _chewieController?.dispose();
    _videoController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final details = ref.watch(mediaDetailsProvider(widget.mediaId));

    if (_error != null) {
      return Center(
        child: Text(
          AppLocalizations.of(context).videoPlayFailed(_error!),
          style: const TextStyle(color: Colors.white70),
          textAlign: TextAlign.center,
        ),
      );
    }

    final chewie = _chewieController;
    if (chewie != null) return Chewie(controller: chewie);

    return details.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) {
        _reportFailure();
        final l10n = AppLocalizations.of(context);
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                describeError(error, l10n),
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: () {
                  _failed = false;
                  ref.invalidate(mediaDetailsProvider(widget.mediaId));
                },
                child: Text(l10n.actionRetry),
              ),
            ],
          ),
        );
      },
      data: (data) {
        final url = data.videoWebUrl;
        if (url == null || session == null) {
          _reportFailure();
          return Center(
            child: Text(
              AppLocalizations.of(context).videoNoRendition,
              style: const TextStyle(color: Colors.white70),
            ),
          );
        }

        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _setup(session, url),
        );
        return const Center(child: CircularProgressIndicator());
      },
    );
  }
}
