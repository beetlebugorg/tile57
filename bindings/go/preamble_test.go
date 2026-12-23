//go:build cgo

package tile57

import (
	"go/ast"
	"go/parser"
	"go/token"
	"path/filepath"
	"regexp"
	"testing"
)

// A cgo preamble that declares an exported Go function breaks the build on
// Windows with Go 1.25 and older: their _cgo_export.h declares the function
// again with dllexport, and the compiler stops at the second declaration.
// The C code that uses an exported function goes in callbacks.c. This test
// reads the source, so it finds the fault on each platform and Go version.
func TestPreamblesDeclareNoExportedFunction(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	exportLine := regexp.MustCompile(`^//export (\w+)`)
	var exported []string
	preambles := map[string]string{}
	for _, name := range files {
		file, err := parser.ParseFile(token.NewFileSet(), name, nil, parser.ParseComments)
		if err != nil {
			t.Fatal(err)
		}
		for _, group := range file.Comments {
			for _, c := range group.List {
				if m := exportLine.FindStringSubmatch(c.Text); m != nil {
					exported = append(exported, m[1])
				}
			}
		}
		for _, d := range file.Decls {
			g, ok := d.(*ast.GenDecl)
			if !ok || g.Tok != token.IMPORT {
				continue
			}
			for _, s := range g.Specs {
				spec := s.(*ast.ImportSpec)
				if spec.Path.Value != `"C"` {
					continue
				}
				// CommentGroup.Text drops the lines of directives, so
				// join the source text of the comments.
				for _, doc := range []*ast.CommentGroup{g.Doc, spec.Doc} {
					if doc == nil {
						continue
					}
					for _, c := range doc.List {
						preambles[name] += c.Text + "\n"
					}
				}
			}
		}
	}
	if len(exported) == 0 || len(preambles) == 0 {
		t.Fatalf("found %d exported functions and %d preambles", len(exported), len(preambles))
	}
	for name, text := range preambles {
		for _, fn := range exported {
			if regexp.MustCompile(`\b` + fn + `\b`).MatchString(text) {
				t.Errorf("%s: the preamble names the exported function %s: move the C code to callbacks.c", name, fn)
			}
		}
	}
}
