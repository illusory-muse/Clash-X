//go:build android

package cxcore

import "errors"

// desktopEngine only exists off Android; this stub keeps the shared
// factory compiling in the Android build.
type desktopEngine struct{}

func newDesktopEngine(string, *engineClient) *desktopEngine { return &desktopEngine{} }
func (e *desktopEngine) Start(*RuntimeConfig) error {
	return errors.New("桌面内核在 Android 构建中不可用")
}
func (e *desktopEngine) Apply(*RuntimeConfig) error { return e.Start(nil) }
func (e *desktopEngine) Patch(RuntimePatch) error   { return e.Start(nil) }
func (e *desktopEngine) NetworkChanged(string)      {}
func (e *desktopEngine) Stop() bool                 { return true }
