enum SourceProviderId {
  scryfallMagicville,
  custom,

  /// A picture imported from a local folder ("Card (Artist) [Set].jpg").
  /// Cards holding one skip the artwork downloads of Fetch Data.
  localFolder;

  String get dbValue => switch (this) {
    SourceProviderId.scryfallMagicville => 'SCRYFALL_MAGICVILLE',
    SourceProviderId.custom => 'CUSTOM',
    SourceProviderId.localFolder => 'LOCAL_FOLDER',
  };
}
