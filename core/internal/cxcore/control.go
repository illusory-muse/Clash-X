package cxcore

import (
	"errors"
	"net/http"
	"strings"

	"clashx/core/internal/application"
)

// These fields form the entire public snapshot. In particular, never serialize
// the full runtime configuration, which also contains credentials.
type runtimeSnapshot struct {
	application.Control
	Protocol         int      `json:"protocol"`
	Host             string   `json:"host"`
	CatalogRevision  string   `json:"catalogRevision,omitempty"`
	Mode             string   `json:"mode"`
	MixedPort        int      `json:"mixedPort"`
	TunEnabled       bool     `json:"tunEnabled"`
	UnifiedDelay     bool     `json:"unifiedDelay"`
	LANIPs           []string `json:"lanIps"`
	RecoveryRequired bool     `json:"recoveryRequired"`
}

// guard holds coreMu. Both reads and publications observe the same lock order
// as WebProfiles.put, so a mode can never be paired with another revision.
func (c *controller) snapshot(w http.ResponseWriter, r *http.Request) {
	general := c.runtime.active
	view := runtimeSnapshot{
		Control: c.control, Protocol: 1, Host: "desktop",
		Mode: general.Mode, MixedPort: general.MixedPort, TunEnabled: general.Tun.Enable,
		UnifiedDelay: general.UnifiedDelay, LANIPs: LANIPs(), RecoveryRequired: c.runtime.uncertain,
	}
	if c.mobile {
		view.Host = "android"
		// The VPN descriptor, not the saved YAML, decides TUN on Android.
		view.TunEnabled = c.tunActive
	} else if c.web != nil {
		view.Host = "web"
		view.CatalogRevision = c.web.revision()
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, view)
}

// The desktop host owns one private writer. Web has catalog CAS, Android
// publishes through the VPN service. Neither may use the desktop command path.
func (c *controller) command(w http.ResponseWriter, r *http.Request, body []byte) {
	if c.web != nil || c.mobile {
		writeJSONError(w, r, http.StatusForbidden, "运行配置由宿主管理")
		return
	}
	var cmd application.Command
	if decodeObject(body, &cmd) != nil {
		writeJSONError(w, r, 400, application.ErrCommand.Error())
		return
	}
	err := c.control.Execute(cmd, func() error {
		if cmd.Mode != nil {
			if !validMode(*cmd.Mode) {
				return application.ErrCommand
			}
			mode := strings.ToLower(*cmd.Mode)
			return c.runtime.patch(RuntimePatch{Mode: &mode}, nil)
		}
		if err := c.interruptDownloads(); err != nil {
			return err
		}
		cfg, err := parseRuntime([]byte(*cmd.Payload), c.home)
		if err != nil {
			return errInvalidProfiles
		}
		return c.runtime.replace(cfg, nil)
	})
	switch {
	case err == nil:
		writeJSON(w, c.control)
	case errors.Is(err, application.ErrStale):
		writeJSONError(w, r, http.StatusConflict, err.Error())
	case errors.Is(err, errInvalidProfiles):
		writeJSONError(w, r, 400, "配置无效，未应用")
	default:
		writeMutationError(w, r, err)
	}
}
