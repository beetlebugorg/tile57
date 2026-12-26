package tile57

import (
	"errors"
	"os"
	"strings"
	"testing"
)

// A source chart where a baked archive must be says so, from a file and from bytes.
func TestOpenOfASourceChart(t *testing.T) {
	const path = "testdata/US5MD1MC.000"
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	_, fromFile := Open(path)
	_, fromBytes := OpenBytes(data)
	for _, err := range []error{fromFile, fromBytes} {
		if !errors.Is(err, ErrParse) || !strings.Contains(err.Error(), "bake it first") {
			t.Errorf("got %v", err)
		}
	}
	if _, err := OpenBytes(data[:20]); !errors.Is(err, ErrParse) || strings.Contains(err.Error(), "bake it first") {
		t.Errorf("a short file: got %v", err)
	}
}
