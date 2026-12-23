package architecture

import (
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// Check all platform variants, including files excluded by the current build.
// A new internal import must describe its direction here. This prevents a
// helper package from silently reintroducing a dependency on the engine.
func TestDependencyDirection(t *testing.T) {
	layers := map[string]map[string]bool{
		"application": {"profiles": true, "policy": true},
		"profiles":    {"policy": true},
		"policy":      {},
		"storage":     {},
		"telemetry":   {},
		"netrefresh":  {},
	}
	for layer, allowed := range layers {
		files, err := os.ReadDir(filepath.Join("..", layer))
		if err != nil {
			t.Fatal(err)
		}
		for _, file := range files {
			name := file.Name()
			if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
				continue
			}
			path := filepath.Join("..", layer, name)
			source, err := parser.ParseFile(token.NewFileSet(), path, nil, parser.ImportsOnly)
			if err != nil {
				t.Fatal(err)
			}
			for _, spec := range source.Imports {
				dep, err := strconv.Unquote(spec.Path.Value)
				if err != nil {
					t.Fatal(err)
				}
				if inside, ok := strings.CutPrefix(dep, "clashx/core/internal/"); ok && allowed[inside] {
					continue
				}
				if strings.HasPrefix(dep, "clashx/") || strings.HasPrefix(dep, "github.com/metacubex/") {
					t.Errorf("%s depends on host or engine package %s", path, dep)
				}
				if layer == "application" || layer == "policy" || layer == "profiles" {
					root, _, _ := strings.Cut(dep, "/")
					if root == "os" || root == "syscall" || root == "net" && dep != "net/url" || root == "database" {
						t.Errorf("%s must receive I/O through an adapter: %s", path, dep)
					}
				}
			}
		}
	}
}
