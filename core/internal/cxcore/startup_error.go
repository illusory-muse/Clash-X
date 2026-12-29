package cxcore

import "errors"

const (
	StartupFailureConfig      = "config"
	StartupFailureEnvironment = "environment"
)

type configStartupError struct{ err error }

func (e *configStartupError) Error() string { return e.err.Error() }
func (e *configStartupError) Unwrap() error { return e.err }

func wrapConfigStartup(err error) error { return &configStartupError{err: err} }

// StartupFailureKind lets hosts distinguish configuration rejection from a
// launch environment problem without parsing localized error text.
func StartupFailureKind(err error) string {
	if err == nil {
		return ""
	}
	var config *configStartupError
	if errors.Is(err, errInvalidProfiles) || errors.Is(err, errProfilesTooLarge) || errors.As(err, &config) {
		return StartupFailureConfig
	}
	return StartupFailureEnvironment
}
