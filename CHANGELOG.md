# Changelog

Changes to the Flutter client in [`app_flutter/`](./app_flutter). The SwiftUI
client in `Photoview/` is unchanged and not versioned here.

Every change raises `version:` in [`app_flutter/pubspec.yaml`](./app_flutter/pubspec.yaml)
— the name and the build number after the `+` — and gets an entry here. The app
shows the running version under Settings › Info.

## 1.13.2 (71) — 2026-12-30

### Fixed

- When the server no longer accepts the sign-in, naming, confirming, merging
  and moving faces, sharing and reading metadata again now lead to the sign-in
  form too, instead of failing again and again.
- Signing out works even when the phone's secure storage cannot be written.
  The app then says that the sign-in is still stored.
- Signing out or switching the server also deletes the originals that were
  fetched to be shared.
- Photos and videos load from a server that names them under another address
  than the one the app uses, and the sign-in is never sent to another host.
- Two servers on one host with different ports each keep their own accepted
  certificate, instead of asking again on every change.
- A video starts one player only. Reading its details again while it was
  being prepared started further ones, which could be heard but not stopped.
- The album tree shows what a scan has found, and stays unfolded.
- Screen readers name each photo and say whether it is ticked, and every
  button that only shows an icon now says what it does.
- With a large system font, the job count on the scanner screen no longer
  squeezes the title.
- The places map has an info button that says which outside services it uses:
  OpenStreetMap for the map images, and the phone's place name service for the
  name of an opened pin. Photos are sent to neither.

## 1.13.1 (68) — 2026-12-30

### Fixed

- **Copying to the phone no longer proposes files for deletion that the server
  still has.** Albums with more than 500 files are read in several pages, and
  a change on the server in between could make files drop out of the list.
  The app now asks for a fixed order, notices when the album changed and
  reads it again; if it keeps changing, it says so instead of going on with
  a list that has holes.
- **Signing in works after moving to a new phone.** Android backed up the
  saved sign-ins, but not the key they are encrypted with, and with such a
  backup restored nothing could be saved any more. The app no longer takes
  part in the backup. If the phone's secure storage cannot be read all the
  same, the sign-in screen offers to reset it after asking.
- **Scrolling on while a list is being refreshed no longer mixes old and
  new.** The timeline could show photos twice, and an album could go back to
  its old content.
- **A short network failure while scrolling no longer throws the list away.**
  Timeline, albums, people and the photos to review keep what is loaded and
  show the reason at the end, with a retry that goes on from there.
- **A photo opened during a short network failure recovers.** It used to stay
  blurred, without details or downloads, until the next sign-in; now it is
  asked for again the next time it is opened. The info sheet and videos
  offer a retry.
- **An incomplete album ZIP is no longer reported as saved.** If the server
  cannot read one of the originals, it breaks the archive off without an
  error. The app now notices, says so and saves nothing.
- **iPhone: "Save Image" in the share sheet** asks for access to the photo
  library, for which the app gave no reason. iOS ends an app for that.
- **Starting a scan of a large library no longer reports a failure while the
  scan runs.** The app waits up to five minutes for the server, which
  answers only after going through the folders, instead of one.

## 1.13.0 (60) — 2026-12-30

### Added

- **See all photos of the albums a search finds.** "All photos" next to
  "Play all" shows the photos and videos of every album found, and of the
  albums below them, album by album under their names, as tiles or list. The
  500 the search itself shows at most do not limit it.

## 1.12.0 (59) — 2026-12-30

### Added

- **See all photos below an album in one go.** The album list and every
  album with sub-albums have "All photos" above the albums: it shows the
  album's own photos and videos, then those of each sub-album in turn, all
  the way down, under the name of the album they are in. It follows the
  chosen order of albums and of photos in an album, and tiles or list. More
  is loaded while scrolling, the gallery pages on from one album to the
  next, and if a page fails, what is there stays and a retry goes on from
  the same place. At the top level, photos lying directly in the root
  folder are included.
- **"Play all" in the album list and in every album**, with the same choice
  as in the search: by album or shuffled, and photos, videos or both.
  Everything below the album is played too.
- The search has the button that switches between tiles and list.

### Changed

- **Search results keep to tiles or list as chosen.** Above 50 hits the
  search switched to a list of names whatever the setting was.
- The iOS build check runs on an Intel Mac, since GitHub had no free arm64
  Mac for it. The app itself is not affected.

## 1.11.0 (57) — 2026-12-20

### Added

- **The places map can play what is on screen.** "Play all" in the map's
  bar plays every photo and video whose pin lies in the part of the map
  that is showing — all of them, not just the one picture a cluster pin
  shows. It asks the same as "Play all" in the search: oldest first or
  shuffled, and photos, videos or both. The media are fetched 200 at a
  time, with when each was taken, since the server returns them in no
  particular order; playing starts once all are there, and media without
  a date come last. When no pin is on screen, or none of the chosen kind,
  the app says so.

## 1.10.0 (56) — 2026-12-19

### Added

- **An album's dates and EXIF data can be read again.** A scan reads when a
  photo was taken, and its EXIF data, only from files it has not seen
  before, so a date changed in a file afterwards never reached the server
  and the photo stayed under the old day. The album's menu (⋮) now has
  "Read dates and EXIF data again": it explains when that is needed, asks
  the server to read the album's own files again — not those of its
  sub-albums — and says how many it updated and how many it could not read.
  The album, the timeline and a photo's details are then loaded again;
  faces, favourites, shares and thumbnails stay as they are. The server
  answers only when it has been through every file, which can take minutes,
  so the app waits up to 15 minutes, shows a progress bar meanwhile and
  keeps the action locked for that album, and never sends it twice on its
  own. Only offered where the server has it (`refreshAlbumMetadata`), which
  the app asks once per server without running it.

## 1.9.0 (55) — 2026-12-18

### Added

- **Albums can be shown A–Z or Z–A.** Settings › Order of albums applies to
  the album list and to the sub-albums inside an album, and is kept on the
  device. The app sorts them itself: case and accents do not matter, and
  numbers count by value, so "Holiday 2" comes before "Holiday 10" and
  "Ärzte" among the A's. Until now the top level came in the database's
  order of the titles, which could put capitals first and umlauts last, and
  the sub-albums in no particular order at all.
- **The photos inside an album can be ordered** by when they were taken,
  oldest or newest first, or by file name, A–Z or Z–A: Settings › Order of
  photos in an album, kept on the device. Oldest first is the default.
  The server sorts, page by page, so a long album stays in order as it loads
  further; file names follow the server database's rules for text. Until now
  the album asked for no order at all, so the server could hand the pages
  back in a different order each time, and a photo could turn up twice or
  not at all. A photo that comes again across the edge of a page now shows
  only once.

### Fixed

- **Photos keep the time and day they were taken.** The server stores when a
  photo was taken as the camera's clock reading, labelled UTC. The app moved
  that into the phone's time zone as if it were an instant, so photos showed
  an hour or two late, and one from late evening under the next day in
  Photos. The timeline and the date in the EXIF panel now show the camera's
  clock. Going to a day cuts it at the server's midnight, so the last hours of
  that day are no longer left out.

## 1.8.0 (52) — 2026-12-14

### Added

- **All albums a search finds can be played in one go.** "Play all" next to
  the albums in the search results shows everything in them and in their
  sub-albums full screen: album by album, oldest first, or shuffled, and
  photos, videos or both. Videos play to their end before it goes on. Every
  album the search finds is included, also those the search limit keeps off
  the screen. In album order it starts at once and loads the rest while
  playing; shuffled, it collects everything first.
- **The time per picture can be changed during a slideshow**, with the clock
  in the bar at the top. It applies at once and is the same setting as in
  Settings.
- **The password manager can remember the sign-in.** User name and password
  are marked for Android's autofill, so Google's password manager or any
  other one offers to save them once the server has accepted them, and fills
  them in with a tap the next time a password is asked for. The app itself
  still keeps only the token, never the password. A password the server
  rejected is not offered for saving. The form no longer tells the password
  manager to drop the sign-in as it closes after a successful one, which
  reached Samsung Pass while its save dialog was already showing.

### Changed

- **Pausing a slideshow also pauses the video on screen**, and going on
  lets it play on.
- **A swipe during a slideshow gives the new picture its full time.** It
  used to get only what was left of the last one's. A video swiped to plays
  to its end.
- **The list view now covers albums too.** The switch between tiles and
  list changed only the photos, so the upper levels of a library, which
  hold nothing but albums, stayed tiles. Albums now follow the same switch:
  one row each, with a small cover, the whole title and an arrow. The album
  overview has the switch as well.

## 1.7.1 (47) — 2026-12-08

### Fixed

- **Copying with deletion no longer deletes a file that is still on the
  server** but that the server offers no original of at the moment. It was
  taken for missing and listed to be deleted.
- **Files whose names would be the same on the phone are all copied.** Names
  that differ only in case or in characters such as `:` and `?` ended up at
  one path, and all but the first were left out without a word. The others
  now carry a number, as in `a_b (12).jpg`.
- **A copy ends when the server stops answering**, after three files in a
  row, instead of waiting out the time limit for every file left. A single
  file the server cannot deliver still does not hold up the others.
- The remains of a cut-off copy that cannot be removed are listed among the
  failures instead of being passed over.
- A file the phone refuses to delete is listed as failed instead of being
  counted as deleted.
- **Replacing a file on the phone can no longer lose both versions.** The
  old one was deleted before the new one had its name; if that last step
  failed, neither was left. The old one is now kept until the new one is in
  place, and comes back if that fails.
- **Copy pairs can no longer be lost to a storage hiccup.** When the phone's
  secure storage failed to answer once, the app took it for no pairs, and
  the next pair saved replaced all the others. It now says that they could
  not be read.
- A copy pair that could not be removed stays in the list, instead of
  vanishing despite the error message.
- Leaving an album, a copy pair's form or a copy while it still waits for
  something no longer opens or closes another screen afterwards.
- Access to a folder picked for a copy pair is given back when the pair is
  not saved with it.
- A server that went back to the older scanner queue is remembered as such,
  instead of being asked for the newer one on every update.
- Right after switching servers, the scan buttons in the album list no
  longer carry the other server's root album; they come back once this
  server's is known.
- A scan that fails after "Show" was tapped says so; before, closing the
  message a second time got in the way.
- "Find matching unnamed faces" also works for a person whose only confirmed
  face is on a photo with another, unconfirmed one of theirs.
- **Assigning matching faces no longer overrides what was decided on the
  photo.** A face given to somebody else in the photo opened by holding it
  stayed ticked and was then moved to this person after all. It now leaves
  the list.

## 1.7.0 (32) — 2026-12-06

### Added

- **Scanning in a folder made at the top of the library.** With a single
  root path the server lists that album's sub-albums instead of the album
  itself, so it could never be opened in the app, and a new folder at the
  top of the root path could only be taken in from the web interface. The
  album list now has a scan button for that root album, with the same
  choice as in an album: only what is new — the new folders, without going
  through the albums already there — or everything. It shows only where the
  server has the scanner and there is such a hidden root album; with
  several root paths each of them is listed and scans on its own.
- Beside it, a **folder button that takes in only the new folders at the
  top in one tap**, without the choice: its other answer rescans the whole
  library, which one slip of the finger should not start. Shown where the
  server has that quick scan.
- **A scrollbar in the scanner's queue**, the same as in the library: it
  stays on screen and can be dragged, so a queue of thousands of albums
  during a scan of the whole library can be gone through in one move.
- **How many scanner jobs are left**, in a line under the scanner's title
  that stays while the queue is scrolled: all of them, and how many are
  being scanned and how many wait.
- **"The server is finding the folders to scan…"** from the moment a scan
  is started until the server has queued it. The server walks all the
  album's folders before it answers and queues nothing until then — for the
  whole library, minutes in which the scanner claimed to be idle and the tap
  seemed to have done nothing. The message stays at the bottom of the
  screen until the answer comes, and the scanner view shows it too. The
  server reports no such phase, so only scans started in the app itself are
  shown this way, not those from the web interface or the server's
  schedule.
- **A copy pair can be removed where it is used**: with the bin beside
  each pair in the choice an album's copy button offers, and with the bin
  in the pair's form. Until now only the menu of the list under Settings
  had it. As there, only the pair is forgotten; the files already copied
  stay on the phone.
- **A scrollbar on the copy screen**, kept on screen and draggable, for
  the list of files to delete or of those that failed, which can run to
  thousands.

### Fixed

- The root album's scan buttons now appear on a real server. They were
  found through the album's `parentAlbum`, which the server answers only
  where it loaded the parent along anyway — never for a single album — so
  the buttons stayed hidden. The root is now taken from the album's path,
  which the server works out on every request.
- **Every scan button disappeared on a server with the newer scanner queue.**
  Newer servers answer the queue as an object — the running jobs, the first
  waiting ones, and counts of all of them — instead of a list of every job.
  The app asked for a job's status to find out whether the server has a
  scanner at all, which the new shape refuses, so it took the server for one
  without. It now asks only what both shapes answer, reads the queue in the
  shape the server has, and falls back to the other shape when a server
  changed since its features were stored. With the new shape, the count of
  jobs left comes from the server, and a line under the list says how many
  more wait that it does not list.
- **Copying an album to the phone no longer fails most files after a short
  network hiccup.** Each file was downloaded over a connection of its own,
  so the server's name was looked up for every one of them; when the
  network's name server failed to answer once, the phone remembered that
  answer, and every file after it failed with "Failed host lookup". The
  copy now keeps one connection for all files, tries a file the network
  broke off again three times with growing pauses, and stops with "could
  not reach the server" when it is still out of reach, instead of listing
  hundreds of failed files.
- **The progress bar of a copy to the phone keeps step with the file
  count** beside it. It followed the bytes, from the sizes the server lists,
  so it filled up early when the server sent more than it listed, and stood
  full while deletions were still under way. It now counts the files, the
  one under way by how much of it has arrived, and the bytes shown never
  run past the total.

## 1.6.0 (22) — 2026-12-03

### Added

- **Copying albums onto the phone, to have them offline** (Android). The new
  phone button in an album pairs it with a folder on the phone, picked in
  the system's folder dialog — on the SD card too, and under Pictures or
  DCIM the photos show in the gallery as well. Per pair: photos, videos or
  both; a name filter by the album filter's rule (each word a piece of the
  file name, all of them); sub-albums or not, each in a folder of its own;
  and whether files the server no longer has are deleted. Copying only ever
  goes from the server to the phone, and takes the originals.
- Before anything changes, the app reads the server and the folder and says
  what it would copy and how much, and lists every file it would delete:
  those in the folder that the filter takes and the server does not have,
  whoever put them there. Files that are neither photos nor videos by their
  extension are never deleted. Files already there with the server's size
  are skipped, so a run that was stopped carries on where it stopped; a file
  whose size changed on the server is copied again.
- The pairs are remembered on the device for each account, under
  Settings › Copy to phone, to run again with one tap, to edit or to remove;
  removing a pair leaves the copied files where they are. A run keeps the
  screen on while the app is open; it does not go on in the background.

### Changed

- **Sharing ticked photos says why a photo could not be fetched.** The
  message that some or all of them could not be fetched now names the
  reason for the first one, such as "The server returned HTTP 500: internal
  server error." — what a server answers for a photo whose file is no longer
  where it was scanned. Before, it only said that nothing could be fetched.

## 1.5.0 (20) — 2026-12-03

### Added

- **Unnamed faces that look like a person, from the person's page.** The
  new menu (⋮) on a person's page has "Find matching unnamed faces": every
  unnamed person is compared with the confirmed faces of everybody, and the
  faces where this person wins the vote are shown — a face that looks more
  like somebody else is not offered. All start out ticked; tap a face to
  leave it out, hold it to see its photo, and assign the rest to the person
  in one go, which also confirms them. Nothing changes before that. The
  server checks the unnamed people in portions of 300, and the faces found
  appear while the rest are still compared; with about 1,800 unnamed people
  the whole run takes a minute and a half. A person without a confirmed
  face has nothing to compare with, and the screen says so. "Re-identify"
  moved into the same menu.

### Changed

- **Filtering albums looks for every word on its own.** In the album tree's
  filter and in the album results of the search, each word typed counts as a
  piece of the name, and all of them have to be there, in any order and case:
  "Haus Kueche" finds "NebenKuechenkoch im Kellerhausflur". Before, the words
  were looked for together, exactly as typed. The search matches the words
  against an album's name and its folder path, as it did for one word; photos
  in the search are still found by the words as typed. A search for several
  words asks the server for the albums with the longest word and narrows them
  down in the app, so a very common word can take a few seconds.

## 1.4.0 (18) — 2026-11-29

### Fixed

- **Search no longer asks about the certificate over and over.** When the
  server's short-lived certificate had been renewed, accepting the new one
  did not unblock the search: it kept failing on an old error from loading
  the search limit and showed the certificate dialog again, until signing out
  and back in. The search limit is now loaded again once a certificate is
  accepted, and so are server features whose check failed on it. Retrying a
  failed search also reloads a search limit that failed to load.

### Added

- **Photos as a list with their file names.** A button in the timeline, in
  every album, on a person's page, on the review list and on a place's photos
  switches between tiles and a list: one row per photo, with a
  small thumbnail and the whole file name beside it, wrapped onto as many
  lines as it needs instead of being cut off. Long names break after `_`, `-`
  and `.` rather than mid-number. The choice applies to every list of photos —
  albums, timeline, a person's page, the review list, places and search — and
  is kept on the device. Rows open and are picked like tiles; videos,
  favourites and the confirmed or to-review marks show as well.
- **From a photo to its album.** A photo opened on a person's page, on the
  review list, in the search results or on a place's photos has an album
  button at the top: it opens the album the photo is in, with
  the same photo open there, so the photos taken around it are a swipe away.
  Framed faces stay framed. In a large album the pages are loaded until the
  photo turns up; if the album no longer holds it, a message says so. Back
  from the album leads to the page the photo was opened from.
- **Confirm and go to the next photo.** With the faces shown, a second
  button beside "Everyone named on this photo is right" confirms the photo
  the same way and then turns to the next one, so going through a person's
  photos takes one tap per photo instead of a tap and a swipe. It is there
  only while the photo has something to confirm and is not the last one; if
  confirming fails, the photo stays on screen with the error.

## 1.3.0 (12) — 2026-11-23

Merging unnamed people whose faces look alike, for a server that knows
`mergeSimilarUnlabeledFaceGroups`. Against any other server nothing changes.

### Added

- **Merge similar unnamed** (People tab): the server compares the faces of
  every unnamed person without a confirmed face and proposes which of them
  are one person. Each proposal shows as its faces. A tap on a face leaves
  its group out, a long press shows its photo. Proposals are merged one by
  one or all at once, exactly as shown — groups left out stay out, and
  proposals turned down are not merged with the rest. A turned-down proposal
  is remembered on the device for this account and stays hidden until "Show
  again". Opening the proposals changes nothing; the button explains this
  first. Searching again after merging can bring new proposals.
- **Naming a proposal while merging it.** "Name…" on a proposal opens the
  person picker: a new person is named on the spot and the proposal merged
  under that name; a person there is takes the proposal's faces straight in.
  Before, a merged proposal was one more unnamed person, to be searched for
  among thousands to give it a name. If only the naming fails, a retry
  names it without merging again.
- **Merged photos on the review list.** On a server with
  `setImageFacesNeedsReview`, the faces of every merged proposal are flagged
  for review, so their photos — which often hold other faces still to sort
  out — turn up on the review list. If only the flagging fails, the message
  says so and a retry flags them without merging again.

### Changed

- The photo's tick clears the review flag of unnamed faces with
  `setImageFacesNeedsReview` where the server has it, instead of confirming
  them and taking it back at once.
- A server feature probed with a mutation now counts as present only when
  its own mutation was validated. The sentinel refused on one mutation used
  to count for every feature probed that way.

## 1.2.0 (9) — 2026-11-23

Confirming faces and re-identifying people, for a server that knows which
faces a person has confirmed. Against any other server nothing changes.

### Added

- **Confirming faces.** With the faces shown on a photo, a new button says
  "everyone named on this photo is right" and confirms every face filed under
  a name; pressed again once all are confirmed, it takes that back. Faces
  without a name stay unconfirmed: to the server, a confirmed face without a
  name is someone of their own, never moved by a run again and pulling
  similar faces in — not knowing a face says neither. Where such a face waits
  for review, the button only marks it as looked at. Confirmed faces are
  framed green and their names carry a ✓, faces an automatic run placed and
  nobody has checked are framed amber. A face filed under someone else by hand
  counts as confirmed by itself.
- **Keeping an unknown face as a person of their own.** Tapping a face
  without a name offers to confirm it without naming it, so that the next
  matching run gathers similar faces to it and the person can be named later.
  The same entry takes it back. For the only face of an unnamed person, the
  dialog no longer offers to take it out without a name, which would only
  have moved it into another unnamed person of one. The dialog is also as
  tall as the screen allows, so the people below its entries are not
  squeezed into a single line.
- **Filters on a person's page:** all, confirmed, unconfirmed and to review,
  each with its count, and a mark on each tile that is confirmed or waits for
  review. Photos opened from the unconfirmed or review filter show their faces
  at once. Ticked photos can be confirmed together, which confirms only this
  person's faces on them.
- **Re-identifying a person.** Their unconfirmed faces are compared with the
  confirmed faces of everybody. The server first says what it would do — how
  many stay, who the others go to, how many match nobody and become people of
  their own — and only a yes to that changes anything. Every face it looked at
  then waits for review.
- **A review list** (People › To review): every photo with a face waiting for
  review, newest first, across all people, so the faces a run sent elsewhere
  can be checked too. It is also offered right after re-identifying.
- **Finding a person by name** on the People tab: the magnifier opens a name
  field, and the list keeps only the people whose name contains what is typed.
  Back or the cross closes it and shows everybody again.
- **"More than once on a photo"**, a filter on a person's page for the photos
  on which more than one face is filed under that person. Often one of them
  is someone else; on a sheet of passport photos or in a mirror, it is right.
  Their faces are shown when such a photo is opened. The filter appears only
  for people who have such photos.
- **A green tick on the People tab** for every person whose faces are all
  confirmed, and a button beside the review list that keeps only the named
  people without it — those with a face still to check. Confirming faces
  updates the ticks.
- **Scanning only what is new in an album.** On a server that knows
  `onlyNewSubAlbums`, the scan button asks: "only what is new" reads the
  album's own photos and takes in folders that are not albums yet — a new
  month in a year album — without going through the sub-albums that are
  there; "everything" scans the album with all its sub-albums, as before.
  Against any other server the button scans everything at once, as it did.
  The app finds out with a request the server refuses before running it, so
  asking never starts a scan.
- **Moving a face onto a photo the person is on already.** A move by hand is
  the user's decision, so the app sends it with the server's duplicate check
  turned off (`allowDuplicates`): a sheet of passport photos, a mirror or a
  photographed album page can hold one person more than once. A server
  without that switch gets the plain move, under its own check.
- **A person that is gone** — merged into someone else elsewhere while the app
  still listed them — is now reported as such, in the app's language, when it
  is opened, moved to, merged into or named. Servers since 7a4ece2 refuse it
  by name; before, they answered with an empty person.

### Changed

- The People tab's buttons for matching unnamed faces and for the review list
  first say what they do, and act only after a yes. Before, a tap on the icon
  started the match at once.

### Fixed

- Re-identifying a person with thousands of faces no longer gives up after a
  minute without a word. The preview asked the server for each person's face
  count, which it recounts for every single face: for 7,500 faces that took
  four minutes instead of 3.5 seconds. The app no longer asks for it, and it
  now waits up to five minutes for re-identifying.
- The frames around faces no longer darken the face inside them. Their
  shadow, there to keep a frame visible on a bright photo, was also painted
  within the frame; it now falls only outside.
- A face can be tapped on a zoomed photo too. The tap was placed on the
  photo with the zoom the photo view reported, which after a double tap
  still held the zoom from before; it is now mapped onto the photo as drawn.
  And on a zoomed photo the photo view took a tap for panning as soon as the
  finger moved a pixel, which a fingertip always does, and dropped it. The
  gallery now tells taps apart itself, from the finger's own movements: one
  finger, moved less than the usual touch slop, not followed by a second tap.

## 1.1.1 (3) — 2026-11-21

Fixes from a CodeRabbit review of pull requests #23 to #27.

### Fixed

- A face as tall as the photo no longer loses its name: with no room above or
  below, the name is kept on the photo, over the face, instead of being placed
  off it and cut away.
- The people list no longer keeps loading pages for a fetch that a newer one
  has already replaced — after two moves in quick succession, a long list sent
  dozens of needless requests. Nor can such a fetch, refused "fewest first" by
  the server, switch the order of the one that replaced it, which mixed two
  orders in one list.
- Moving photos to a new person: when they were taken out but naming the new
  person failed for any reason, not only an untrusted certificate, the message
  now says where the photos are and offers to try naming it again. Before, the
  new person stayed unnamed with no way back, as the photos were no longer
  there to be picked again.
- Moving, splitting and naming send nothing to an account signed in to after
  the action started — neither right away nor when tried again. Signing in to
  another server meanwhile could otherwise have moved, split or renamed
  whatever has the same numbers there. The message then offers no retry, as it
  could only fail again.
- A server that splits faces off without naming the new group no longer
  produces "Moved to …" for a name that was never given; the message says the
  photos were split off as a new person.
- A person's page drops photos from the selection once they are no longer
  there. After a move that went half through, it kept counting them as
  selected, and Back only ended the picking.
- "Retry" and "Review certificate" on a message whose page has been left
  meanwhile now say that it cannot be tried again from there, instead of
  doing nothing.
- Filing faces from the photo view or a person's page: the answer is shown even
  when that screen was closed while the request ran. A move that went half
  through was otherwise never reported.

## 1.1.0 (2) — 2026-11-21

### Added

- **Settings › Info** shows the app's version and build number, read from the
  build rather than written into the code, and opens the About dialog with the
  licence and the licences of the packages the app is built from.
- This changelog. From here on every change raises the version and is listed
  here; a test fails when the version in `pubspec.yaml` has no entry.

## 1.0.0 (1)

Everything up to and including pull request #26, before versions were kept.
The README describes what the client does; in short:

- Sign-in with saved servers, private certificate authorities and pinned
  certificates.
- Timeline, albums with an album tree, places map, search with media,
  full-resolution photo view with EXIF, slideshow, downloads and sharing.
- Scanner controls.
- People: naming, merging, matching the unnamed, sorting by name or photo count
  either way round, moving faces from a person's page or from the photo with
  its face frames, and a name filter in the person picker. Every move is
  confirmed first.
- Translations in the 18 languages of the Photoview web client.
