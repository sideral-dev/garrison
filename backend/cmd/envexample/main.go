// Command envexample prints the reference .env.example. `make generate` runs it.
package main

import (
	"fmt"
	"os"

	"github.com/sideral-dev/garrison/backend/internal/platform/config"
)

func main() {
	if _, err := fmt.Fprint(os.Stdout, config.EnvExample()); err != nil {
		os.Exit(1)
	}
}
