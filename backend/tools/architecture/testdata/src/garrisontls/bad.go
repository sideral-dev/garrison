package garrisontls

import (
	secure "crypto/tls"
)

type (
	Settings = secure.Config
	Wrapper  struct{ *Settings }
)

func unsafeClients(w Wrapper) {
	_ = &secure.Config{}               // want "garrisontls"
	_ = new(Settings)                  // want "garrisontls"
	w.MinVersion = secure.VersionTLS12 // want "garrisontls"
	w.Settings.CurvePreferences = nil  // want "garrisontls"
	w.InsecureSkipVerify = true        // want "garrisontls"
	_ = &w.MinVersion                  // want "garrisontls"
}

var pointerList = []*Settings{{}} // want "garrisontls"
