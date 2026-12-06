// JackdawCore holds the models and hashing that need no C2PA, so the lock-screen
// capture extension can use them without linking the C2PA library. Everything that
// imports JackdawKit sees them too.
@_exported import JackdawCore
