package cxcore

import (
	"errors"
	"strings"

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/tunnel"

	"clashx/core/internal/application"
)

// These fields form the entire public snapshot. In particular, never serialize
// config.General, which also contains credentials and platform-specific fields.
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
	g := executor.GetGeneral()
	view := runtimeSnapshot{
		Control: c.control, Protocol: 1, Host: "desktop",
		Mode: g.Mode.String(), MixedPort: g.MixedPort, TunEnabled: g.Tun.Enable,
		UnifiedDelay: g.UnifiedDelay, LANIPs: LANIPs(), RecoveryRequired: c.runtime.uncertain,
	}
	if c.mobile {
		view.Host = "android"
	} else if c.web != nil {
		view.Host = "web"
		view.CatalogRevision = c.web.revision()
	}
	w.Header().Set("Cache-Control", "no-store")
	render.JSON(w, r, view)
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
			mode, ok := tunnel.ModeMapping[strings.ToLower(*cmd.Mode)]
			if !ok {
				return application.ErrCommand
			}
			return c.runtime.patch(runtimePatch{Mode: &mode}, nil)
		}
		if err := c.interruptDownloads(); err != nil {
			return err
		}
		cfg, err := parseRuntime([]byte(*cmd.Payload))
		if err != nil {
			return errInvalidProfiles
		}
		return c.runtime.replace(cfg, nil)
	})
	switch {
	case err == nil:
		render.JSON(w, r, c.control)
	case errors.Is(err, application.ErrStale):
		writeJSONError(w, r, http.StatusConflict, err.Error())
	case errors.Is(err, errInvalidProfiles):
		writeJSONError(w, r, 400, "配置无效，未应用")
	default:
		writeMutationError(w, r, err)
	}
}
