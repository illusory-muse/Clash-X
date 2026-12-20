//go:build cx_web

package main

import (
	"embed"
	"io/fs"
	"os"

	"clashx/core/internal/webhost"
)

//go:embed all:web
var bundle embed.FS

func main() {
	files, err := fs.Sub(bundle, "web")
	if err != nil {
		panic(err)
	}
	os.Exit(webhost.Run(os.Args[1:], files))
}
