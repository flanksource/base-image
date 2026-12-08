package smoke

import (
	"runtime"
	"testing"
)

func TestRunsOnLinux(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Fatalf("expected the Linux builder, got %s", runtime.GOOS)
	}
}
