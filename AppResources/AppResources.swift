// Images and music for the app (Resources/).
// They live in their own target so the unit tests can link AppModule:
// a test target can't load an iOS app target's own resource bundle.
// The app finds them inside the nested "Focus Mail_AppResources.bundle" (see HomeBackground.swift).
enum AppResources {}
