// Draw a first chart: print the name and the scale of an ENC chart, draw it by
// day and by night, and ask what is at one point.
//
// usage: go run . CHART.000
//
// It writes day.png and night.png in the current folder. The examples for
// JavaScript and Tcl do the same (docs/docs/guides/bindings.md).
package main

import (
	"fmt"
	"log"
	"os"

	tile57 "github.com/beetlebugorg/tile57/bindings/go"
)

// The harbor of Annapolis, and a buoy south of it.
const (
	lon, lat, zoom   = -76.48, 38.974, 15
	buoyLon, buoyLat = -76.4725278, 38.9471111
	width, height    = 800, 600
)

func main() {
	log.SetFlags(0)
	if len(os.Args) != 2 {
		log.Fatal("usage: first-chart CHART.000")
	}
	if err := run(os.Args[1]); err != nil {
		log.Fatal(err)
	}
}

func run(path string) error {
	// Bake the source chart to an archive, and open the archive.
	archive, err := tile57.BakeChart(path)
	if err != nil {
		return err
	}
	chart, err := tile57.OpenBytes(archive)
	if err != nil {
		return err
	}
	// Close gives the memory of the engine back.
	defer chart.Close()

	// The source has the name of the chart, and the archive has its scale.
	charts, err := tile57.Charts(path)
	if err != nil {
		return err
	}
	fmt.Printf("%s 1:%d\n", charts[0].Name, chart.Info().NativeScale)

	// One picture for the day, and one for the night.
	for _, picture := range []struct {
		file   string
		scheme tile57.Scheme
	}{
		{"day.png", tile57.SchemeDay},
		{"night.png", tile57.SchemeNight},
	} {
		m := tile57.MarinerDefaults()
		m.Scheme = picture.scheme
		png, err := chart.PNG(lon, lat, zoom, width, height, m)
		if err != nil {
			return err
		}
		if err := os.WriteFile(picture.file, png, 0o644); err != nil {
			return err
		}
		fmt.Println("wrote", picture.file)
	}

	// What is at the buoy? The attributes come as JSON.
	found, err := chart.Query(buoyLon, buoyLat, 16, nil)
	if err != nil {
		return err
	}
	for _, f := range found {
		if f.Class == "BOYLAT" {
			fmt.Println(f.Class, f.S57)
		}
	}
	return nil
}
