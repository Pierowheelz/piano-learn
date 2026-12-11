import 'dart:io';

/// The private song collection (Pierowheelz/piano-learn-songs), checked out beside this repo.
/// Tests that use it are skipped when it isn't there.
const privateSongs = '../piano-learn-songs';

/// Its catalogue folders, as passed to tool/build_catalogue.dart.
const privateCatalogues = ['$privateSongs/church', '$privateSongs/soundtracks'];

final String? skipWithoutPrivateSongs =
    Directory(privateSongs).existsSync() ? null : 'needs the private songs checked out at $privateSongs';
