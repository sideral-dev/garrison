package good

import (
	"crypto/tls"
	"net/http"
)

type Visual struct {
	CurvePreferences []int
	MinVersion       int
}
type Box[T any] struct{ Value T }

func (v *Visual) Set() { v.CurvePreferences = nil }

func check(client *http.Client, config *tls.Config) {
	var v Visual
	v.MinVersion = 2
	v.Set()
	_ = (*Visual).Set
	_ = v.Set
	_ = Box[*http.Client]{Value: client}
	_ = config.MinVersion
}
