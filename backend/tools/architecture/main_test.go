package main

import (
	"slices"
	"testing"

	"golang.org/x/tools/go/analysis/analysistest"
)

func TestAnalyzers(t *testing.T) {
	t.Parallel()
	rules := analyzers()
	var got []string
	for _, rule := range rules {
		got = append(got, rule.Name)
	}
	if !slices.Equal(got, []string{"garrisontls", "garrisonhttp"}) {
		t.Fatalf("analyzers() = %v, want TLS and HTTP checks", got)
	}
	for _, rule := range rules {
		t.Run(rule.Name, func(t *testing.T) {
			t.Parallel()
			patterns := []string{rule.Name, "good"}
			if rule.Name == "garrisonhttp" {
				patterns = append(patterns, "github.com/sideral-dev/garrison/backend/internal/platform/httpserver")
			}
			analysistest.Run(t, analysistest.TestData(), rule, patterns...)
		})
	}
}
