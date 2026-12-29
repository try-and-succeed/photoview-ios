# All photos of an album and everything below it

Approved by the user on 2026-12-29.

## Intent

See and play everything under any level of the album tree in one go, without
opening each sub-album. Search results should follow the chosen tiles or list.

## Approaches

1. **Album by album** (picked): an album's own media, then each sub-album in
   turn, under its name. Starts at once and loads while scrolling.
2. **All mixed by date**: the server cannot sort across albums, so everything
   would have to be fetched before the first photo.

The photos get a screen of their own rather than following the sub-albums:
below hundreds of album tiles nobody would reach them.

## Design

- The album list and every album start with a line of buttons. "Play all"
  is always there; "All photos" only where there are sub-albums, as it would
  otherwise repeat the album. Not in the app bar, which is full on a phone.
- Both walk the same way (`AlbumWalk`): sub-albums in the chosen album order,
  media in the chosen order of photos in an album, each album and item once.
- The top level includes the root album the album list leaves out, so photos
  lying directly in it are not missed.
- A failed page keeps what is there and offers a retry that goes on from the
  same place. Nothing is retried by itself.
- The rows are one lazy list, not two slivers per album: a library can have
  thousands of albums.
- Search: the switch to compact rows above 50 hits is removed, and the
  layout button is added. The ceiling of 500 per section stays.

## Plan

1. `AlbumWalk` in `state/album_playlist.dart`, used by the search playlist
   and by `belowPlaylistProvider`; `playlistPage` takes a `MediaOrder`.
2. `photosBelowProvider` in `state/photos_below.dart`.
3. `screens/all_photos_screen.dart` and the buttons on both album screens.
4. Search layout.
5. Translations, changelog, version 1.12.0, release APK.

Tests: order and deduplication of the walk, resuming after a failure, empty
albums skipped, both screens' buttons, the gallery running across albums,
search tiles above 50 hits.
