//go:build !android || !cgo

package cxcore

import "errors"

// androidEngine only exists in the Android build; this stub keeps the
// mobile entry points compiling on desktop.
type androidEngine struct{ fd int }

func newAndroidEngine(fd int) *androidEngine { return &androidEngine{fd: fd} }
func (e *androidEngine) bind(*engineClient)  {}
func (e *androidEngine) Start(*RuntimeConfig) error {
	return errors.New("Android 内核仅在 Android 构建中可用")
}
func (e *androidEngine) Apply(*RuntimeConfig) error { return e.Start(nil) }
func (e *androidEngine) Patch(RuntimePatch) error   { return e.Start(nil) }
func (e *androidEngine) NetworkChanged(string)      {}
func (e *androidEngine) Stop() bool                 { return true }

// PlatformHost mirrors the Android callback surface for compilation.
type PlatformHost struct {
	Protect        func(fd int) bool
	ResolveUID     func(protocol int, source, target string) int
	ResolvePackage func(uid int) string
	SystemDNS      func() string
	NetworkInfo    func() string
}

func SetPlatformHost(*PlatformHost) error { return nil }
