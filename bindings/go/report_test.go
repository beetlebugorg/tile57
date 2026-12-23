//go:build cgo

package tile57

import (
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

// record writes one ISO 8211 record: a leader, a directory, and the fields.
func record(id byte, fields ...[]byte) []byte {
	var dir, area []byte
	for i := 0; i < len(fields); i += 2 {
		data := append(append([]byte{}, fields[i+1]...), 0x1e)
		dir = append(dir, fmt.Sprintf("%s%03d%04d", fields[i], len(data), len(area))...)
		area = append(area, data...)
	}
	dir = append(dir, 0x1e)
	start := 24 + len(dir)
	head := fmt.Sprintf("%05d3%c 1 09%05d   3404", start+len(area), id, start)
	return append(append([]byte(head), dir...), area...)
}

// update writes update n of the sample chart: one new obstruction.
func update(n int, edition string) []byte {
	le16, le32 := binary.LittleEndian.AppendUint16, binary.LittleEndian.AppendUint32
	dsid := append([]byte{10, 1, 0, 0, 0, 2, 5}, fmt.Sprintf("US5MD1MC.%03d\x1f%s\x1f%d\x1f        20261222", n, edition, n)...)
	dsid = append(dsid, "03.1\x01\x1f2.0\x1f\x02\x26\x02\x1f"...)
	rcid := uint32(4000000 + n)
	vrid := append(le32([]byte{110}, rcid), 1, 0, 1)
	lat, lon := int32(389700000), int32(-764800000)
	sg2d := le32(le32(nil, uint32(lat)), uint32(lon))
	frid := append(le32([]byte{100}, rcid), 1, 2, 86, 0, 1, 0, 1)
	foid := le16(le32(le16(nil, 550), rcid), 1)
	attf := append(le16(nil, 179), "2\x1f"...)
	attf = append(le16(attf, 187), "3\x1f"...)
	fspt := append(le32([]byte{110}, rcid), 255, 255, 255)
	out := record('L', []byte("0000"), []byte("0000;&   "))
	out = append(out, record('D', []byte("DSID"), dsid)...)
	out = append(out, record('D', []byte("VRID"), vrid, []byte("SG2D"), sg2d)...)
	return append(out, record('D', []byte("FRID"), frid, []byte("FOID"), foid, []byte("ATTF"), attf, []byte("FSPT"), fspt)...)
}

func TestReportNamesEachUpdateThatIsNotUsed(t *testing.T) {
	base, err := os.ReadFile("testdata/US5MD1MC.000")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "US5MD1MC.000")
	write := func(name string, data []byte) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("US5MD1MC.000", base)
	charts, err := Charts(path)
	if err != nil || len(charts) != 1 {
		t.Fatalf("Charts: %v %v", charts, err)
	}
	edition := charts[0].Edition
	write("US5MD1MC.001", update(1, edition))
	write("US5MD1MC.002", update(2, edition))
	if r, err := SourceReports(path); err != nil || !r.Complete || r.Charts[0].Source.Update != 2 {
		t.Fatalf("two updates: %+v %v", r, err)
	}

	write("US5MD1MC.004", update(4, edition))
	r, err := SourceReports(path)
	if err != nil {
		t.Fatal(err)
	}
	src := r.Charts[0].Source
	if r.Complete || src.Update != 2 || len(src.Unused) != 2 || src.Unused[0].File != "US5MD1MC.003" ||
		src.Unused[0].Reason != "missing" || src.Unused[1].Reason != "gap" {
		t.Fatalf("a gap: %+v", src)
	}

	// The features have it too, also when no feature has the class.
	for _, class := range []string{"OBSTRN", "TSSLPT"} {
		feats, fr, err := FeaturesReport(path, class)
		if err != nil || fr == nil || fr.Complete || len(fr.Charts) != 1 || len(fr.Charts[0].Source.Unused) != 2 {
			t.Fatalf("FeaturesReport %s: %+v %v", class, fr, err)
		}
		if (len(feats) == 0) != (class == "TSSLPT") {
			t.Fatalf("FeaturesReport %s: %d features", class, len(feats))
		}
	}

	// The archive of the bake has the same report.
	archive, err := BakeChart(path)
	if err != nil {
		t.Fatal(err)
	}
	s, err := OpenBytes(archive)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	ar, err := s.Report()
	if err != nil || ar.Complete || ar.Charts[0].Source == nil || len(ar.Charts[0].Source.Unused) != 2 {
		t.Fatalf("the archive: %+v %v", ar, err)
	}

	// The same features with the updates: two obstructions more than the base.
	with, err := Features(path, "OBSTRN")
	if err != nil {
		t.Fatal(err)
	}
	alone, err := FeaturesBytes(base, "OBSTRN")
	if err != nil {
		t.Fatal(err)
	}
	if len(with) != len(alone)+2 {
		t.Fatalf("%d obstructions with the updates, %d in the base", len(with), len(alone))
	}
	if b, err := SourceReportBytes(base); err != nil || b.Complete || b.Charts[0].Source.Looked {
		t.Fatalf("bytes alone: %+v %v", b, err)
	}
}

func TestAChartWithNoFeaturesIsAnError(t *testing.T) {
	empty := record('L', []byte("0000"), []byte("0000;&   "))
	path := filepath.Join(t.TempDir(), "TS5EMPTY.000")
	if err := os.WriteFile(path, empty, 0o644); err != nil {
		t.Fatal(err)
	}
	for name, call := range map[string]func() error{
		"Charts":        func() error { _, err := Charts(path); return err },
		"Features":      func() error { _, err := Features(path, "DEPARE"); return err },
		"FeaturesBytes": func() error { _, err := FeaturesBytes(empty, "DEPARE"); return err },
		"SourceReports": func() error { _, err := SourceReports(path); return err },
		"BakeChart":     func() error { _, err := BakeChart(path); return err },
	} {
		if err := call(); !errors.Is(err, ErrParse) {
			t.Errorf("%s: %v, want ErrParse", name, err)
		}
	}
}
