//go:build android || (!linux && !windows && !darwin)

package cxcore

// Android delivers ConnectivityManager callbacks from VpnService through JNI.
func startPlatformNetworkEvents(func(string)) (func(), error) {
	return func() {}, nil
}
