package httpserver

import (
	"log/slog"
	"testing"
	"time"
)

func TestNewServerTimeouts(t *testing.T) {
	t.Parallel()

	logger := slog.New(slog.DiscardHandler)
	tests := []struct {
		name           string
		requestTimeout time.Duration
		wantRead       time.Duration
		wantWrite      time.Duration
	}{
		{name: "zero uses default floor", requestTimeout: 0, wantRead: 15 * time.Second, wantWrite: 20 * time.Second},
		{name: "below floor uses default", requestTimeout: 5 * time.Second, wantRead: 15 * time.Second, wantWrite: 20 * time.Second},
		{name: "above floor respected", requestTimeout: 30 * time.Second, wantRead: 30 * time.Second, wantWrite: 35 * time.Second},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			server := newServer(t.Context(), Options{
				Logger:         logger,
				RequestTimeout: tt.requestTimeout,
			})
			if server.ReadTimeout != tt.wantRead {
				t.Errorf("ReadTimeout = %v, want %v", server.ReadTimeout, tt.wantRead)
			}
			if server.WriteTimeout != tt.wantWrite {
				t.Errorf("WriteTimeout = %v, want %v", server.WriteTimeout, tt.wantWrite)
			}
		})
	}
}
