//go:build linux

package update

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestWorkerReadyAndFailure(t *testing.T) {
	for _, ok := range []bool{true, false} {
		path := filepath.Join(t.TempDir(), "stub")
		script := "#!/bin/sh\nexit 1\n"
		if ok {
			script = "#!/bin/sh\nprintf '\\001' >&3\n"
		}
		if err := os.WriteFile(path, []byte(script), 0700); err != nil {
			t.Fatal(err)
		}
		activated := false
		ran, err := runWorker(context.Background(), path, false, func() error { activated = true; return nil })
		if ran != ok || activated != ok || (err == nil) != ok {
			t.Fatal(ran, activated, err)
		}
	}
}
