package httpserver

import "net/http"

func NewProbeClient(tr http.RoundTripper, redirect func(*http.Request, []*http.Request) error) {
	const disabled = 0
	_ = http.Client{}                                                          // want "garrisonhttp"
	_ = http.Client{Timeout: 1, Transport: tr}                                 // want "garrisonhttp"
	_ = http.Client{Timeout: disabled, Transport: tr, CheckRedirect: redirect} // want "garrisonhttp"
	_ = http.Client{Timeout: 1, Transport: nil, CheckRedirect: redirect}       // want "garrisonhttp"
	_ = http.Client{Timeout: 1, Transport: tr, CheckRedirect: redirect}
}

func unrelated(tr http.RoundTripper, redirect func(*http.Request, []*http.Request) error) {
	_ = http.Client{Timeout: 1, Transport: tr, CheckRedirect: redirect} // want "garrisonhttp"
}
