//go:build cgo

package tile57

import (
	"errors"
	"math"
	"os"
	"path/filepath"
	"testing"
)

// Close twice, and every call after Close, give an error wrapping
// ErrSourceClosed (or a zero value) and never a crash.
func TestSourceCloseTwiceAndUseAfterClose(t *testing.T) {
	src, err := OpenBytes(bakeTestCell(t))
	if err != nil {
		t.Fatalf("OpenBytes: %v", err)
	}
	// Good control: an open source renders.
	if _, err := src.Query(-76.4, 38.9, 14, nil); err != nil {
		t.Fatalf("Query on an open source: %v", err)
	}
	if err := src.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}
	if err := src.Close(); err != nil {
		t.Fatalf("second Close: %v", err)
	}
	if _, err := src.PNG(-76.4, 38.9, 14, 64, 64, MarinerDefaults()); !errors.Is(err, ErrSourceClosed) {
		t.Fatalf("PNG after Close: %v, want ErrSourceClosed", err)
	}
	if _, err := src.Query(-76.4, 38.9, 14, nil); !errors.Is(err, ErrSourceClosed) {
		t.Fatalf("Query after Close: %v, want ErrSourceClosed", err)
	}
	if _, err := src.Coverage(); !errors.Is(err, ErrSourceClosed) {
		t.Fatalf("Coverage after Close: %v, want ErrSourceClosed", err)
	}
	if err := src.Surface(-76.4, 38.9, 14, 64, 64, MarinerDefaults(), &SurfaceFuncs{}); !errors.Is(err, ErrSourceClosed) {
		t.Fatalf("Surface after Close: %v, want ErrSourceClosed", err)
	}
	if info := src.Info(); info != (ChartInfo{}) {
		t.Fatalf("Info after Close: %+v, want zero", info)
	}
	_ = src.Meta()
	_ = src.Scamin()
}

func TestComposeCloseTwiceAndUseAfterClose(t *testing.T) {
	src, err := OpenBytes(bakeTestCell(t))
	if err != nil {
		t.Fatalf("OpenBytes: %v", err)
	}
	defer src.Close()
	c, err := OpenComposeCharts([]*Source{src}, "")
	if err != nil {
		t.Fatalf("OpenComposeCharts: %v", err)
	}
	// Good control.
	if _, _, err := c.Tile(10, 292, 391); err != nil {
		t.Fatalf("Tile on an open compositor: %v", err)
	}
	if err := c.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}
	if err := c.Close(); err != nil {
		t.Fatalf("second Close: %v", err)
	}
	if _, _, err := c.Tile(10, 292, 391); !errors.Is(err, ErrSourceClosed) {
		t.Fatalf("Tile after Close: %v, want ErrSourceClosed", err)
	}
	if _, err := c.PNG(-76.4, 38.9, 14, 64, 64, MarinerDefaults()); !errors.Is(err, ErrSourceClosed) {
		t.Fatalf("PNG after Close: %v, want ErrSourceClosed", err)
	}
	if err := c.Surface(-76.4, 38.9, 14, 64, 64, MarinerDefaults(), nil); !errors.Is(err, ErrSourceClosed) {
		t.Fatalf("Surface after Close: %v, want ErrSourceClosed", err)
	}
	if m := c.Meta(); m != (ComposeMeta{}) {
		t.Fatalf("Meta after Close: %+v, want zero", m)
	}
}

// A nil or empty callback set skips every callback rather than crashing, and
// a call with bad arguments returns an error that wraps ErrBadArg.
func TestSurfaceCallbacksAndBadArgs(t *testing.T) {
	src, err := OpenBytes(bakeTestCell(t))
	if err != nil {
		t.Fatalf("OpenBytes: %v", err)
	}
	defer src.Close()
	if err := src.Surface(-76.4, 38.9, 14, 256, 256, MarinerDefaults(), nil); err != nil {
		t.Fatalf("Surface with nil callbacks: %v", err)
	}
	if err := src.Surface(-76.4, 38.9, 14, 256, 256, MarinerDefaults(), &SurfaceFuncs{}); err != nil {
		t.Fatalf("Surface with empty callbacks: %v", err)
	}
	// Good control: a fill callback is called.
	fills := 0
	cb := &SurfaceFuncs{FillArea: func(SurfaceFeature, WorldRings, RGBA, bool) { fills++ }}
	if err := src.Surface(-76.4, 38.9, 13, 512, 512, MarinerDefaults(), cb); err != nil {
		t.Fatalf("Surface: %v", err)
	}
	if fills == 0 {
		t.Fatal("no fill reached the callback")
	}
	for _, v := range []float64{math.NaN(), math.Inf(1), 1e300} {
		if err := src.Surface(v, 38.9, 14, 256, 256, MarinerDefaults(), cb); !errors.Is(err, ErrBadArg) {
			t.Fatalf("Surface lon=%v: %v, want ErrBadArg", v, err)
		}
	}
	// A zoom must be finite; a huge finite zoom clamps to the served range.
	for _, v := range []float64{math.NaN(), math.Inf(1), math.Inf(-1)} {
		if _, err := src.Query(-76.4, 38.9, v, nil); !errors.Is(err, ErrBadArg) {
			t.Fatalf("Query zoom=%v: %v, want ErrBadArg", v, err)
		}
	}
	m := MarinerDefaults()
	m.SizeScale = math.Inf(1)
	if _, err := src.PNG(-76.4, 38.9, 14, 64, 64, m); !errors.Is(err, ErrBadArg) {
		t.Fatalf("PNG with an infinite size scale: %v, want ErrBadArg", err)
	}
}

// The progress callback reaches Go through the address of its handle; a nil
// callback is also accepted.
func TestBakeTreeProgress(t *testing.T) {
	if _, err := os.Stat(testCell); err != nil {
		t.Skipf("no test cell: %v", err)
	}
	in := t.TempDir()
	cell, _ := os.ReadFile(testCell)
	if err := os.WriteFile(filepath.Join(in, filepath.Base(testCell)), cell, 0o644); err != nil {
		t.Fatal(err)
	}
	calls := 0
	n, err := BakeTree(in, t.TempDir(), 1, func(done, total int) { calls++ })
	if err != nil || n != 1 {
		t.Fatalf("BakeTree: n=%d err=%v", n, err)
	}
	if calls == 0 {
		t.Fatal("the progress callback was never called")
	}
	if n, err := BakeTree(in, t.TempDir(), 1, nil); err != nil || n != 1 {
		t.Fatalf("BakeTree with nil progress: n=%d err=%v", n, err)
	}
}

func TestBakeFilesFeatureLinks(t *testing.T) {
	if _, err := os.Stat(testCell); err != nil {
		t.Skipf("no test cell: %v", err)
	}
	d := DefaultBakeOptions()
	if !d.Aux || d.FeatureLinks {
		t.Fatalf("DefaultBakeOptions = %+v, want Aux on and FeatureLinks off", d)
	}
	dir := t.TempDir()
	plain := filepath.Join(dir, "plain.pmtiles")
	links := filepath.Join(dir, "links.pmtiles")
	if n, err := BakeFiles([]string{testCell}, []string{plain}, 1, d, nil); err != nil || n != 1 {
		t.Fatalf("BakeFiles default: n=%d err=%v", n, err)
	}
	d.FeatureLinks = true
	if n, err := BakeFiles([]string{testCell}, []string{links}, 1, d, nil); err != nil || n != 1 {
		t.Fatalf("BakeFiles feature links: n=%d err=%v", n, err)
	}
	a, _ := os.Stat(plain)
	b, _ := os.Stat(links)
	if b.Size() <= a.Size() {
		t.Fatalf("the feature links add no bytes: %d <= %d", b.Size(), a.Size())
	}
}
