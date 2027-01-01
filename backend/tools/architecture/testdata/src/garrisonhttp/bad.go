package garrisonhttp

import (
	network "net/http"
)

type Alias = network.Client

func unsafeClients() {
	_ = &network.Client{} // want "garrisonhttp"
	var client Alias      // want "garrisonhttp"
	_ = client
	_ = new(Alias)  // want "garrisonhttp"
	_ = []Alias{{}} // want "garrisonhttp"
}

var pointerList = []*Alias{{}} // want "garrisonhttp"
