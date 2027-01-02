//go:build cgo

package tile57

// Raw S-57 access, handle-free: per-chart metadata, GeoJSON feature extraction,
// and exchange-set catalogue decode — everything a host previously parsed from
// S-57/ISO-8211 itself. With these, a host's S-57 knowledge shrinks to file
// staging conventions (.000/.NNN, ENC_ROOT/, CATALOG.031 as opaque bytes).

/*
#include <stdlib.h>
#include "tile57.h"
*/
import "C"

import (
	"encoding/json"
	"fmt"
	"strings"
	"unsafe"
)

// ChartRecord is one chart's identity + coverage, as recorded in its DSID/DSPM
// after the applied update chain.
type ChartRecord struct {
	Name      string     `json:"name"`      // chart stem, e.g. "US5MD1MC"
	Scale     int        `json:"scale"`     // DSPM CSCL (1:N)
	Edition   string     `json:"edition"`   // DSID EDTN
	Update    string     `json:"update"`    // DSID UPDN (last applied update)
	IssueDate string     `json:"issueDate"` // DSID ISDT, YYYYMMDD
	Agency    int        `json:"agency"`    // DSID AGEN (550 = NOAA)
	BBox      [4]float64 `json:"bbox"`      // [west, south, east, north]
	HasBBox   bool       `json:"-"`
}

// Charts returns the per-chart metadata of the S-57 data at path — one .000 file
// (with its update chain applied) or a whole ENC_ROOT directory — for a host's
// chart-database scan.
func Charts(path string) ([]ChartRecord, error) {
	if path == "" {
		return nil, fmt.Errorf("tile57: empty path: %w", ErrEmptyInput)
	}
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_charts(cPath, &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, statusError(st, &cerr)
	}
	if out == nil {
		return nil, nil
	}
	raw := tileBytes(out, outLen)
	var wire []struct {
		ChartRecord
		BBox []float64 `json:"bbox"`
	}
	if err := json.Unmarshal(raw, &wire); err != nil {
		return nil, fmt.Errorf("tile57: chart metadata decode: %w", err)
	}
	infos := make([]ChartRecord, len(wire))
	for i, w := range wire {
		infos[i] = w.ChartRecord
		if len(w.BBox) == 4 {
			copy(infos[i].BBox[:], w.BBox)
			infos[i].HasBBox = true
		}
	}
	return infos, nil
}

// UnusedUpdate is one update that is not in a chart.
type UnusedUpdate struct {
	File   string `json:"file"`   // e.g. "US5MD1MC.002"; "" for bytes with no name
	Update int    `json:"update"` // the update number, 0 when the file states none
	// Reason is missing, gap, in_base, other_edition, other_chart, other_factors,
	// damaged, unreadable, or wrong_crc. in_base is no fault: a re-issued base has
	// its earlier updates in it.
	Reason string `json:"reason"`
	Text   string `json:"text"` // the reason for a person
}

// SourceReport is what an open did with the files of one source chart.
type SourceReport struct {
	Standard string `json:"standard"` // "s57" or "s101"
	// Looked is false when nothing looked for updates: the chart is a base from
	// bytes alone, and it can have updates.
	Looked  bool `json:"looked"`
	Applied int  `json:"applied"` // the number of update files in the chart
	Update  int  `json:"update"`  // the update number that the chart is at
	// Complete is true when the chart has each update that is there, and lacks no
	// record.
	Complete bool `json:"complete"`
	// Cancelled is true when the producer withdrew the chart. Its features are the
	// last ones it had.
	Cancelled      bool           `json:"cancelled"`
	MissingRecords int            `json:"missingRecords"` // the records that a cut file lacks
	Unused         []UnusedUpdate `json:"unused"`
}

// ChartReport is the report of one chart. Source is nil for an archive that does
// not say: an older bake, or the archive of another program.
type ChartReport struct {
	File   string        `json:"file"`
	Name   string        `json:"name"`
	Source *SourceReport `json:"source"`
}

// LostChart is a source chart that did not open.
type LostChart struct {
	File string `json:"file"`
	Text string `json:"text"`
}

// Report says what is in a chart or in a set of charts. A chart that lacks an
// update opens and draws as a complete one does, so ask for the report before
// you use a chart for navigation.
type Report struct {
	Complete bool          `json:"complete"`
	Charts   []ChartReport `json:"charts"`
	Lost     []LostChart   `json:"lost"`
}

func decodeReport(out *C.uint8_t, outLen C.size_t) (*Report, error) {
	var r Report
	if err := json.Unmarshal(tileBytes(out, outLen), &r); err != nil {
		return nil, fmt.Errorf("tile57: report decode: %w", err)
	}
	return &r, nil
}

// SourceReports says what is in each source chart at path, one .000 file or a
// whole ENC_ROOT: the update that the chart is at, and each update that is not
// used, with the reason. It parses each chart.
func SourceReports(path string) (*Report, error) {
	if path == "" {
		return nil, fmt.Errorf("tile57: empty path: %w", ErrEmptyInput)
	}
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_report(cPath, &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, statusError(st, &cerr)
	}
	return decodeReport(out, outLen)
}

// SourceReportBytes is [SourceReports] over in-memory base .000 bytes. Bytes have
// no folder, so Looked and Complete are false.
func SourceReportBytes(base []byte) (*Report, error) {
	if len(base) == 0 {
		return nil, fmt.Errorf("tile57: empty chart bytes: %w", ErrEmptyInput)
	}
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_report_bytes((*C.uint8_t)(unsafe.Pointer(&base[0])), C.size_t(len(base)), &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, statusError(st, &cerr)
	}
	return decodeReport(out, outLen)
}

// CatalogEntry is one CATD record of an exchange-set catalogue (CATALOG.031).
type CatalogEntry struct {
	File     string     `json:"file"`     // recorded path, '/'-normalised
	LongName string     `json:"longName"` // LFIL — the human chart title ("" when absent)
	Impl     string     `json:"impl"`     // "BIN" (a chart), "ASC", "TXT"
	BBox     [4]float64 `json:"bbox"`     // [west, south, east, north]
	HasBBox  bool       `json:"-"`
}

// CatalogEntries decodes a CATALOG.031 exchange-set catalogue. Not chart-scoped:
// the catalogue describes an exchange set, not an open chart.
func CatalogEntries(catalog []byte) ([]CatalogEntry, error) {
	if len(catalog) == 0 {
		return nil, nil
	}
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_catalog((*C.uint8_t)(unsafe.Pointer(&catalog[0])), C.size_t(len(catalog)), &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, statusError(st, &cerr)
	}
	if out == nil {
		return nil, nil
	}
	raw := tileBytes(out, outLen)
	var wire []struct {
		CatalogEntry
		BBox []float64 `json:"bbox"`
	}
	if err := json.Unmarshal(raw, &wire); err != nil {
		return nil, fmt.Errorf("tile57: catalogue decode: %w", err)
	}
	entries := make([]CatalogEntry, len(wire))
	for i, w := range wire {
		entries[i] = w.CatalogEntry
		if len(w.BBox) == 4 {
			copy(entries[i].BBox[:], w.BBox)
			entries[i].HasBBox = true
		}
	}
	return entries, nil
}

// Feature is one S-57 feature from [Features]: its class acronym, the full
// attribute map (acronym → raw string value), and GeoJSON geometry.
type Feature struct {
	Class    string            // e.g. "DEPARE"
	Attrs    map[string]string // full S-57 attribute set, e.g. {"DRVAL1":"3.6"}
	Type     string            // GeoJSON type: Point/MultiPoint/LineString/MultiLineString/Polygon
	Geometry json.RawMessage   // the GeoJSON geometry object (lon/lat; soundings carry depth as a 3rd coord)
}

// Features returns the features of the S-57 data at path (one chart, updates
// applied, or a whole ENC_ROOT) for the given object-class acronyms (e.g.
// "DEPARE", "DRGARE"), parsed without portrayal. A whole-ENC_ROOT extraction
// walks every chart — the caller owns that cost. The result does not say that a
// chart lacks an update: use [FeaturesReport] when that matters.
func Features(path string, classes ...string) ([]Feature, error) {
	feats, _, err := FeaturesReport(path, classes...)
	return feats, err
}

// FeaturesReport is [Features] with what the charts lack. The [Report] has only
// the charts that are not complete or are cancelled. It is nil when each chart
// is complete and nothing matched, or when classes is empty.
func FeaturesReport(path string, classes ...string) ([]Feature, *Report, error) {
	if path == "" {
		return nil, nil, fmt.Errorf("tile57: empty path: %w", ErrEmptyInput)
	}
	if len(classes) == 0 {
		return nil, nil, nil
	}
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	cs := C.CString(strings.Join(classes, ","))
	defer C.free(unsafe.Pointer(cs))
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_features(cPath, cs, &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, nil, statusError(st, &cerr)
	}
	return decodeFeatures(out, outLen)
}

// FeaturesBytes is [Features] over in-memory base .000 bytes (read from a
// zip member, say). No update chain is applied, so the features are those of the
// base: [SourceReportBytes] says so to a program.
func FeaturesBytes(base []byte, classes ...string) ([]Feature, error) {
	if len(base) == 0 {
		return nil, fmt.Errorf("tile57: empty chart bytes: %w", ErrEmptyInput)
	}
	if len(classes) == 0 {
		return nil, nil
	}
	cs := C.CString(strings.Join(classes, ","))
	defer C.free(unsafe.Pointer(cs))
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_features_bytes((*C.uint8_t)(unsafe.Pointer(&base[0])), C.size_t(len(base)), cs, &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, statusError(st, &cerr)
	}
	feats, _, err := decodeFeatures(out, outLen)
	return feats, err
}

// Object is one object from [Objects]: a place, and the words that the chart
// details show for it.
type Object struct {
	Class    string   // e.g. "BOYLAT"
	Name     string   // the name in the chart, or ""
	Title    string   // e.g. "Q G 1s"
	Subtitle string   // or ""
	Notes    []string // the notes of the chart as text
	Lon, Lat float64  // inside an area, or on a line
}

// Objects returns one place and the words of each object of the given classes
// at path (one chart, updates applied, or a whole ENC_ROOT), for a search.
// Soundings and features with no geometry are left out. The [Report] is as in
// [FeaturesReport].
func Objects(path string, classes ...string) ([]Object, *Report, error) {
	if path == "" {
		return nil, nil, fmt.Errorf("tile57: empty path: %w", ErrEmptyInput)
	}
	if len(classes) == 0 {
		return nil, nil, nil
	}
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	cs := C.CString(strings.Join(classes, ","))
	defer C.free(unsafe.Pointer(cs))
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_objects(cPath, cs, &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, nil, statusError(st, &cerr)
	}
	return decodeObjects(out, outLen)
}

// ObjectsBytes is [Objects] over in-memory base .000 bytes. No update chain is
// applied, and the [Report] says so.
func ObjectsBytes(base []byte, classes ...string) ([]Object, *Report, error) {
	if len(base) == 0 {
		return nil, nil, fmt.Errorf("tile57: empty chart bytes: %w", ErrEmptyInput)
	}
	if len(classes) == 0 {
		return nil, nil, nil
	}
	cs := C.CString(strings.Join(classes, ","))
	defer C.free(unsafe.Pointer(cs))
	var out *C.uint8_t
	var outLen C.size_t
	var cerr C.tile57_error
	if st := C.tile57_enc_objects_bytes((*C.uint8_t)(unsafe.Pointer(&base[0])), C.size_t(len(base)), cs, &out, &outLen, &cerr); st != C.TILE57_OK {
		return nil, nil, statusError(st, &cerr)
	}
	return decodeObjects(out, outLen)
}

// decodeObjects unmarshals the collection of tile57_enc_objects and frees it.
func decodeObjects(out *C.uint8_t, outLen C.size_t) ([]Object, *Report, error) {
	if out == nil {
		return nil, nil, nil
	}
	var fc struct {
		Features []struct {
			Geometry struct {
				Coordinates [2]float64 `json:"coordinates"`
			} `json:"geometry"`
			Properties struct {
				Class    string   `json:"class"`
				Name     string   `json:"name"`
				Title    string   `json:"title"`
				Subtitle string   `json:"subtitle"`
				Notes    []string `json:"notes"`
			} `json:"properties"`
		} `json:"features"`
		Report *Report `json:"report"`
	}
	if err := json.Unmarshal(tileBytes(out, outLen), &fc); err != nil {
		return nil, nil, fmt.Errorf("tile57: object decode: %w", err)
	}
	var objs []Object
	for _, f := range fc.Features {
		p, at := f.Properties, f.Geometry.Coordinates
		objs = append(objs, Object{p.Class, p.Name, p.Title, p.Subtitle, p.Notes, at[0], at[1]})
	}
	return objs, fc.Report, nil
}

// decodeFeatures unmarshals an engine GeoJSON FeatureCollection buffer (freeing
// it) into []Feature and its report. A nil buffer (nothing matched, and nothing
// to report) decodes to nil, and so does an empty list of features.
func decodeFeatures(out *C.uint8_t, outLen C.size_t) ([]Feature, *Report, error) {
	if out == nil {
		return nil, nil, nil
	}
	raw := tileBytes(out, outLen)
	var fc struct {
		Features []struct {
			Geometry   json.RawMessage   `json:"geometry"`
			Properties map[string]string `json:"properties"`
		} `json:"features"`
		Report *Report `json:"report"`
	}
	if err := json.Unmarshal(raw, &fc); err != nil {
		return nil, nil, fmt.Errorf("tile57: feature decode: %w", err)
	}
	if len(fc.Features) == 0 {
		return nil, fc.Report, nil
	}
	feats := make([]Feature, len(fc.Features))
	for i, f := range fc.Features {
		var g struct {
			Type string `json:"type"`
		}
		_ = json.Unmarshal(f.Geometry, &g)
		feats[i] = Feature{
			Class:    f.Properties["class"],
			Attrs:    f.Properties,
			Type:     g.Type,
			Geometry: f.Geometry,
		}
		delete(feats[i].Attrs, "class")
	}
	return feats, fc.Report, nil
}
