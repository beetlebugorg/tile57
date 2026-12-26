//go:build cgo

package tile57

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

// The symbols along a line stand at a distance that depends on the width of a
// drawn tile, so the same tile has other points for 256 and for 512 pixels.
func TestSetPxPerTile(t *testing.T) {
	Warmup()
	path := filepath.Join(t.TempDir(), "US5MD1MC.pmtiles")
	if err := os.WriteFile(path, bakeTestCell(t), 0o644); err != nil {
		t.Fatal(err)
	}
	c, err := OpenCompose([]string{path})
	if err != nil {
		t.Fatal(err)
	}
	tile := func(px uint32) []byte {
		if err := c.SetPxPerTile(px); err != nil {
			t.Fatal(err)
		}
		b, _, err := c.Tile(14, 4711, 6263)
		if err != nil || len(b) == 0 {
			t.Fatalf("tile at %d px: %d bytes, %v", px, len(b), err)
		}
		return b
	}
	first, wide := tile(0), tile(512)
	if !bytes.Equal(first, tile(256)) {
		t.Error("0 must leave the default of 256")
	}
	if len(wide) <= len(first) {
		t.Errorf("at 512 px a line has room for more symbols: %d bytes, and %d at 256", len(wide), len(first))
	}
	c.Close()
	if err := c.SetPxPerTile(512); !errors.Is(err, ErrSourceClosed) {
		t.Errorf("closed: %v", err)
	}
}
